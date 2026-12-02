-- ============================================================================
-- Registro de dispositivos (Anubis) · 011: «uso sin registro» con LA PERSONA que no se ha registrado.
--
-- Corrige el enfoque de 010: lo que se anota ya no es quién avisa, sino QUIÉN USA el dispositivo sin haberse registrado
-- (lo identifica el jefe de equipo, que consta como quien lo anota).
--
-- · `uso_sin_registro` ahora acepta `usuario` (una persona activa de la lista, la que lo usa sin haberse registrado):
--     · libre   → lo coge `usuario` (queda a su nombre desde ahora);
--     · cogido por X → se anota que X lo deja («Pasa a <usuario>», traspaso automático) y lo coge `usuario`.
--   El caso se guarda YA CERRADO como «identificado» (queda a nombre de la persona: no hay nada abierto) y sigue pendiente de avisar a
--   Pedro, que recibe quién es la persona, quién lo anotó y cuántas veces le ha pasado en 30 días.
-- · Sin `usuario` («No sé quién es») todo sigue como en 010: lo coge «Sin registrar», caso abierto, `cree` opcional, y se cierra solo
--   cuando alguien lo asigna o lo devuelve (Pasar / Cogerlo yo / Dejar).
-- · `persona` sigue siendo quien lo anota (jefe de equipo; de la lista, sin PIN). `por` del caso = esa persona.
-- · Los casos llevan `usuario` en `sr_resumen` (estadísticas y listado) y en el aviso para Pedro; `sr_resumen` suma `identificados`,
--   `sin_identificar` y el ranking `por_persona` (quién lo hace más veces). El cierre admite el valor nuevo «identificado».
--
-- Requiere 010. Se puede volver a ejecutar sin romper nada. No cambia las acciones de supabase/dispositivos.ts (no hay que redesplegar).
-- Para deshacer: 011_deshacer.sql y volver a ejecutar 010.
-- ============================================================================

alter table registro.usos_sin_registro add column if not exists usuario text;     -- quién lo usa sin haberse registrado (nulo = sin identificar)

do $$ begin
  alter table registro.usos_sin_registro drop constraint if exists usos_sin_registro_cierre_check;
  alter table registro.usos_sin_registro drop constraint if exists usos_sr_cierre_ck;
  alter table registro.usos_sin_registro add constraint usos_sr_cierre_ck check (cierre in ('devuelto', 'asignado', 'identificado'));
end $$;

create index if not exists usos_sr_usuario on registro.usos_sin_registro (lower(usuario), ts desc) where usuario is not null;

-- ── Bloque de casos para estadísticas y para Centinela ──────────────────────
create or replace function registro.sr_resumen(p_desde timestamptz, p_max int) returns jsonb
language sql stable security definer set search_path = registro, pg_temp as $$
  select jsonb_build_object(
    'total',    (select count(*)::int from registro.usos_sin_registro where ts >= p_desde),
    'abiertos', (select count(*)::int from registro.usos_sin_registro where cerrado_ts is null),
    'identificados',   (select count(*)::int from registro.usos_sin_registro where ts >= p_desde and usuario is not null),
    'sin_identificar', (select count(*)::int from registro.usos_sin_registro where ts >= p_desde and usuario is null),
    'pendientes_aviso', (select count(*)::int from registro.usos_sin_registro where avisado_ts is null and ts > now() - interval '7 days'),
    'por_dispositivo', coalesce((
      select jsonb_agg(jsonb_build_object('dispositivo', x.dispositivo, 'veces', x.n) order by x.n desc, x.dispositivo)
        from (select dispositivo, count(*)::int as n from registro.usos_sin_registro where ts >= p_desde
               group by dispositivo order by count(*) desc, dispositivo limit 10) x), '[]'::jsonb),
    'por_persona', coalesce((
      select jsonb_agg(jsonb_build_object('persona', x.persona, 'veces', x.n) order by x.n desc, x.persona)
        from (select min(usuario) as persona, count(*)::int as n from registro.usos_sin_registro
               where ts >= p_desde and usuario is not null
               group by lower(btrim(usuario)) order by count(*) desc, min(usuario) limit 10) x), '[]'::jsonb),
    'casos', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', u.id, 'ts', u.ts, 'dispositivo_id', u.dispositivo_id, 'dispositivo', u.dispositivo, 'grupo', u.grupo,
               'por', u.por, 'usuario', u.usuario, 'cree', u.cree, 'nota', u.nota, 'antes', u.antes,
               'abierto', u.cerrado_ts is null, 'cerrado_ts', u.cerrado_ts, 'cierre', u.cierre, 'cierre_a', u.cierre_a, 'cierre_por', u.cierre_por,
               'avisado', u.avisado_ts is not null,
               'minutos', greatest(round(extract(epoch from (coalesce(u.cerrado_ts, now()) - u.ts)) / 60)::int, 0))
             order by u.ts desc, u.id desc)
        from (select * from registro.usos_sin_registro where ts >= p_desde order by ts desc, id desc limit greatest(p_max, 1)) u), '[]'::jsonb)
  );
$$;

-- ── Registrar un uso sin registro (pulsación larga) ─────────────────────────
-- args: dispositivo_id,
--       persona (quién lo anota: jefe de equipo, de la lista),
--       usuario (quién lo usa sin haberse registrado, de la lista; vacío = «No sé quién es»),
--       cree (solo sin `usuario`: quién cree que es, libre, 60), nota (opcional, 200),
--       tiene (quién lo tenía en la pantalla de quien anota; vacío = libre. Si ya no coincide se rechaza con «cambio»).
create or replace function registro.a_uso_sin_registro(a jsonb) returns jsonb
language plpgsql security definer set search_path = registro, pg_temp as $$
declare
  d       registro.dispositivos%rowtype;
  v_por   text;
  v_usu   text;
  v_cree  text := nullif(left(btrim(coalesce(a->>'cree', '')), 60), '');
  v_nota  text := nullif(left(btrim(coalesce(a->>'nota', '')), 200), '');
  v_esp   text := btrim(coalesce(a->>'tiene', ''));
  v_ahora timestamptz;
begin
  select nombre into v_por from registro.personas
   where activo and lower(btrim(nombre)) = lower(btrim(coalesce(a->>'persona', '')));
  if not found then raise exception 'Elige quién eres (la persona tiene que estar en la lista de Ajustes).'; end if;

  if nullif(btrim(coalesce(a->>'usuario', '')), '') is not null then
    select nombre into v_usu from registro.personas
     where activo and lower(btrim(nombre)) = lower(btrim(a->>'usuario'));
    if not found then raise exception 'Elige quién lo está usando (tiene que estar en la lista de Ajustes).'; end if;
  end if;

  select * into d from registro.dispositivos
   where id = (a->>'dispositivo_id')::uuid and activo for update;
  if not found then raise exception 'No encuentro ese dispositivo.'; end if;

  if d.tiene = 'Sin registrar' then
    return registro.estado() || jsonb_build_object('ya', true);       -- ya estaba anotado como uso sin registro (se asigna con Pasar)
  end if;
  if lower(coalesce(d.tiene, '')) <> lower(v_esp) then
    return registro.estado() || jsonb_build_object('ok', false, 'codigo', 'cambio', 'tiene', d.tiene,
             'error', case when d.tiene is null then 'Ahora está libre: la pantalla estaba desfasada. Vuelve a intentarlo.'
                           else 'Ahora lo tiene ' || d.tiene || ': la pantalla estaba desfasada. Vuelve a intentarlo.' end);
  end if;
  if v_usu is not null and lower(coalesce(d.tiene, '')) = lower(v_usu) then
    raise exception '% ya figura con %: no hay nada que registrar.', v_usu, d.nombre;
  end if;

  v_ahora := registro.ts_movimiento('{}'::jsonb, d.id);
  if d.tiene is not null then
    insert into registro.movimientos (ts, dispositivo_id, dispositivo, persona, accion, nota, por, automatico, desde)
    values (v_ahora, d.id, d.nombre, d.tiene, 'dejar', 'Pasa a ' || coalesce(v_usu, 'Sin registrar'), v_por, true, d.desde);
  end if;

  if v_usu is not null then
    -- identificado: queda a nombre de la persona (caso cerrado desde el primer momento, pendiente de avisar a Pedro)
    insert into registro.movimientos (ts, dispositivo_id, dispositivo, persona, accion, nota, por)
    values (v_ahora, d.id, d.nombre, v_usu, 'coger', concat_ws(' · ', 'Lo usaba sin registrarse', v_nota), v_por);
    update registro.dispositivos set tiene = v_usu, desde = v_ahora where id = d.id;
    insert into registro.usos_sin_registro (ts, dispositivo_id, dispositivo, grupo, por, usuario, nota, antes, cerrado_ts, cierre, cierre_a, cierre_por)
    values (v_ahora, d.id, d.nombre, d.grupo, v_por, v_usu, v_nota, d.tiene, v_ahora, 'identificado', v_usu, v_por);
  else
    -- sin identificar: lo coge «Sin registrar» hasta que alguien lo asigne o lo devuelva
    insert into registro.movimientos (ts, dispositivo_id, dispositivo, persona, accion, nota, por)
    values (v_ahora, d.id, d.nombre, 'Sin registrar', 'coger',
            nullif(concat_ws(' · ', case when v_cree is not null then 'Cree que es: ' || v_cree end, v_nota), ''), v_por);
    update registro.dispositivos set tiene = 'Sin registrar', desde = v_ahora where id = d.id;
    insert into registro.usos_sin_registro (ts, dispositivo_id, dispositivo, grupo, por, cree, nota, antes)
    values (v_ahora, d.id, d.nombre, d.grupo, v_por, v_cree, v_nota, d.tiene);
  end if;
  return registro.estado();
end $$;

-- ── Avisar a Pedro: reclamar los casos pendientes / deshacer la marca (con PIN: lo usa Centinela) ────────
-- Igual que en 010 + `usuario` y cuántas veces le ha pasado a esa persona en 30 días.
create or replace function registro.a_aviso_sin_registro(a jsonb) returns jsonb
language plpgsql security definer set search_path = registro, pg_temp as $$
declare
  v_modo text := coalesce(a->>'modo', '');
  v_ids  bigint[];
  v_res  jsonb;
begin
  if v_modo = 'reclamar' then
    with c as (
      select id from registro.usos_sin_registro
       where avisado_ts is null and ts > now() - interval '7 days'
       order by id limit 20 for update skip locked
    ), u as (
      update registro.usos_sin_registro s set avisado_ts = clock_timestamp() from c where s.id = c.id returning s.*
    )
    select coalesce(jsonb_agg(jsonb_build_object(
             'id', u.id, 'ts', u.ts, 'dispositivo_id', u.dispositivo_id, 'dispositivo', u.dispositivo, 'grupo', u.grupo,
             'por', u.por, 'usuario', u.usuario, 'cree', u.cree, 'nota', u.nota, 'antes', u.antes,
             'abierto', u.cerrado_ts is null, 'cerrado_ts', u.cerrado_ts, 'cierre', u.cierre, 'cierre_a', u.cierre_a, 'cierre_por', u.cierre_por,
             'veces_dispositivo_30d', (select count(*)::int from registro.usos_sin_registro z where z.dispositivo_id = u.dispositivo_id and z.ts >= now() - interval '30 days'),
             'veces_persona_30d', case when u.usuario is null then null
                                       else (select count(*)::int from registro.usos_sin_registro z
                                              where lower(btrim(z.usuario)) = lower(btrim(u.usuario)) and z.ts >= now() - interval '30 days') end,
             'veces_total_30d', (select count(*)::int from registro.usos_sin_registro z where z.ts >= now() - interval '30 days'))
           order by u.id), '[]'::jsonb) into v_res from u;
    return jsonb_build_object('ok', true, 'casos', v_res);
  elsif v_modo = 'liberar' then
    if jsonb_typeof(a->'ids') is distinct from 'array' then raise exception 'Faltan los ids.'; end if;
    select coalesce(array_agg(x::bigint), '{}') into v_ids from jsonb_array_elements_text(a->'ids') x;
    update registro.usos_sin_registro set avisado_ts = null where id = any (v_ids) and ts > now() - interval '7 days';
    return jsonb_build_object('ok', true);
  end if;
  raise exception 'Modo no válido.';
end $$;

-- ── Permisos: nada público ──────────────────────────────────────────────────
revoke all on schema registro from public, anon, authenticated;
revoke all on all tables    in schema registro from public, anon, authenticated;
revoke all on all functions in schema registro from public, anon, authenticated;
revoke execute on function public.rd_accion(text, text, jsonb) from public, anon, authenticated;
grant  execute on function public.rd_accion(text, text, jsonb) to service_role;
