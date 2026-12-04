-- ============================================================================
-- Deshacer 012 (el nombre sigue a Centinela): deja `sync_centinela` como en 009 (solo serie y estado) y quita la columna `origen_nombre`.
-- Los nombres que ya se hayan cambiado en Anubis por la sincronización se quedan como están.
-- ============================================================================

create or replace function registro.a_sync_centinela(a jsonb) returns jsonb
language plpgsql security definer set search_path = registro, pg_temp as $$
declare
  it        jsonb;
  ak        jsonb;
  d         registro.dispositivos%rowtype;
  v_items   jsonb := case when jsonb_typeof(a->'items') = 'array' then a->'items' else '[]'::jsonb end;
  v_acks    jsonb := case when jsonb_typeof(a->'acks') = 'array' then a->'acks' else '[]'::jsonb end;
  v_sim     boolean := coalesce((a->>'simular')::boolean, false);
  v_origen  text; v_oid text; v_serie text; v_est text; v_nota text; v_nombre text; v_grupo text; v_nom_final text; v_n int;
  v_vinc int := 0; v_crea int := 0; v_estd int := 0; v_sin int := 0; v_esp int := 0; v_ign int := 0;
  v_pend    jsonb;
  v_crear_d boolean := coalesce((a->'crear'->>'dispositivos')::boolean, false);
  v_crear_m boolean := coalesce((a->'crear'->>'maquinaria')::boolean, true);
  v_sinv    jsonb := '[]'::jsonb; v_sinv_n int := 0;
begin
  if jsonb_array_length(v_items) > 500 or jsonb_array_length(v_acks) > 500 then raise exception 'Demasiados datos de golpe.'; end if;

  begin
    -- 1) lo que Centinela ya ha reflejado
    for ak in select * from jsonb_array_elements(v_acks) loop
      if jsonb_typeof(ak->'id') = 'number' then
        update registro.cambios_estado
           set aplicado = true, aplicado_ts = clock_timestamp(),
               resultado = case when coalesce((ak->>'ok')::boolean, true) then null else left('ERROR: ' || coalesce(ak->>'error', ''), 200) end
         where id = (ak->>'id')::bigint and fuente = 'anubis' and not aplicado;
      end if;
    end loop;

    -- 2) altas y estados que manda Centinela
    for it in select * from jsonb_array_elements(v_items) loop
      v_origen := it->>'origen';
      v_oid    := nullif(left(btrim(coalesce(it->>'origen_id', '')), 40), '');
      v_est    := lower(btrim(coalesce(it->>'estado', '')));
      v_nota   := nullif(left(btrim(coalesce(it->>'nota', '')), 200), '');
      v_serie  := nullif(left(btrim(coalesce(it->>'serie', '')), 80), '');
      v_nombre := nullif(left(btrim(coalesce(it->>'nombre', '')), 80), '');
      if v_origen not in ('dispositivos', 'maquinaria') or v_oid is null
         or v_est not in ('operativo', 'fallo', 'averiado', 'reparacion', 'baja') then
        v_ign := v_ign + 1; continue;
      end if;
      if not (v_est = any (registro.estados_permitidos(case when v_origen = 'maquinaria' then 'Máquina' else 'Otro' end, v_origen))) then
        v_ign := v_ign + 1; continue;
      end if;

      d := null;
      select * into d from registro.dispositivos where origen = v_origen and origen_id = v_oid for update;
      if not found and v_serie is not null then
        -- primera vez: se vincula con el dispositivo de Anubis que tiene ese mismo número de serie y aún no está vinculado
        select * into d from registro.dispositivos
         where origen is null and serie is not null and lower(btrim(serie)) = lower(v_serie)
           and (v_origen = 'maquinaria') = (grupo = 'Máquina')
         order by activo desc, creado limit 1 for update;
        if found then
          update registro.dispositivos set origen = v_origen, origen_id = v_oid where id = d.id;
          d.origen := v_origen; d.origen_id := v_oid;
          v_vinc := v_vinc + 1;
        end if;
      end if;
      if d.id is null and v_origen = 'maquinaria' then
        -- las máquinas de Anubis se copiaron de Centinela con su número («#9 Torito…» = máquina 9): si la serie no coincide, vale el número
        select * into d from registro.dispositivos
         where origen is null and grupo = 'Máquina' and nombre ~ ('^#\s*' || v_oid || '(\s|$)')
         order by activo desc, creado limit 1 for update;
        if found then
          update registro.dispositivos set origen = v_origen, origen_id = v_oid where id = d.id;
          d.origen := v_origen; d.origen_id := v_oid;
          v_vinc := v_vinc + 1;
        end if;
      end if;

      if d.id is null then
        -- alta nueva desde Centinela (lo dado de baja no se da de alta)
        if v_est = 'baja' then v_ign := v_ign + 1; continue; end if;
        if (v_origen = 'maquinaria' and not v_crear_m) or (v_origen = 'dispositivos' and not v_crear_d) then
          v_sinv_n := v_sinv_n + 1;
          if jsonb_array_length(v_sinv) < 30 then
            v_sinv := v_sinv || jsonb_build_array(jsonb_build_object('origen', v_origen, 'origen_id', v_oid, 'nombre', v_nombre, 'serie', v_serie));
          end if;
          continue;
        end if;
        v_grupo := case when v_origen = 'maquinaria' then 'Máquina'
                        when it->>'grupo' in ('Móvil / lector', 'Ordenador', 'Impresora', 'Otro') then it->>'grupo' else 'Otro' end;
        v_nom_final := coalesce(v_nombre, '#' || v_oid);
        v_n := 1;
        while exists (select 1 from registro.dispositivos where lower(btrim(nombre)) = lower(btrim(v_nom_final))) loop
          v_n := v_n + 1;
          v_nom_final := left(coalesce(v_nombre, '#' || v_oid), 74) || ' (' || v_n || ')';
        end loop;
        insert into registro.dispositivos (nombre, grupo, serie, origen, origen_id)
        values (v_nom_final, v_grupo, v_serie, v_origen, v_oid) returning * into d;
        v_crea := v_crea + 1;
        if v_est <> 'operativo' then
          perform registro.fijar_estado(d.id, v_est, v_nota, 'Centinela', 'centinela');
          v_estd := v_estd + 1;
        end if;
        continue;
      end if;

      -- ya existe: la serie la manda Centinela; el estado también, salvo que un cambio hecho en Anubis esté esperando
      if v_serie is not null and d.serie is distinct from v_serie then
        update registro.dispositivos set serie = v_serie where id = d.id;
      end if;
      if exists (select 1 from registro.cambios_estado c where c.dispositivo_id = d.id and c.fuente = 'anubis' and not c.aplicado) then
        v_esp := v_esp + 1; continue;
      end if;
      if v_est = 'operativo' then v_nota := null; end if;
      if d.estado = v_est and d.estado_nota is not distinct from v_nota then
        v_sin := v_sin + 1;
      else
        perform registro.fijar_estado(d.id, v_est, v_nota, 'Centinela', 'centinela');
        v_estd := v_estd + 1;
      end if;
    end loop;

    -- 3) lo que se ha cambiado en Anubis y Centinela todavía tiene que reflejar (en orden)
    select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'origen', c.origen, 'origen_id', c.origen_id, 'estado', c.estado,
                                                  'nota', case when c.estado = 'operativo' then null else c.nota end, 'por', c.por, 'ts', c.ts, 'dispositivo', x.nombre) order by c.id), '[]'::jsonb)
      into v_pend
      from (select * from registro.cambios_estado where fuente = 'anubis' and not aplicado and origen is not null order by id limit 100) c
      join registro.dispositivos x on x.id = c.dispositivo_id;

    if v_sim then raise exception 'simulado'; end if;
  exception when raise_exception then
    if sqlerrm <> 'simulado' then raise; end if;
  end;

  return jsonb_build_object('ok', true, 'simulado', v_sim,
    'resumen', jsonb_build_object('vinculados', v_vinc, 'creados', v_crea, 'estados', v_estd, 'sin_cambio', v_sin, 'esperando', v_esp, 'ignorados', v_ign,
                                  'sin_vincular', v_sinv_n),
    'sin_vincular', v_sinv,
    'pendientes', coalesce(v_pend, '[]'::jsonb));
end $$;

alter table registro.dispositivos drop column if exists origen_nombre;

revoke all on all functions in schema registro from public, anon, authenticated;
