-- ============================================================================
-- Registro de dispositivos (Anubis) · 010: «uso sin registro» (alguien usa un dispositivo o máquina sin haberse apuntado).
--
-- · Acción nueva `uso_sin_registro` (pulsación larga → «Lo usa alguien sin registrarse»; sin PIN, la puede hacer cualquier persona de la
--   lista, que consta como quien avisa). El dispositivo queda COGIDO por «Sin registrar» (nombre reservado) desde ese momento:
--     · libre   → lo coge «Sin registrar»;
--     · cogido por X → se anota que X lo deja («Pasa a Sin registrar», como un traspaso) y lo coge «Sin registrar».
--   Se guarda un CASO en `usos_sin_registro` con quién avisa, quién cree que es (texto libre, opcional), una nota (opcional) y, si lo
--   tenía alguien, quién figuraba antes. Solo puede haber un caso abierto por dispositivo.
-- · El caso se CIERRA solo cuando el dispositivo deja de estar en manos de «Sin registrar» (un disparador sobre `dispositivos.tiene`):
--   «devuelto» si queda libre (Dejar, baja…) o «asignado» si pasa a una persona (Pasar, Cogerlo yo): así no hay que tocar coger, dejar ni pasar.
-- · Aviso a Pedro: cada caso nuevo queda «pendiente de avisar» (`avisado_ts` nulo). Centinela (con el PIN guardado) lo RECLAMA con
--   `aviso_sin_registro` (modo reclamar: marca y devuelve los pendientes; modo liberar: deshace la marca si el correo falla) y manda el
--   correo; así sale una sola vez por caso, aunque se cierre antes de que Centinela mire. `estado()` trae `sin_registro` (casos abiertos,
--   para pintarlos) y `sin_registro_pend` (cuántos faltan por avisar, para que Centinela solo pregunte cuando hay algo).
-- · Estadísticas: `estadisticas` trae un bloque `sin_registro` (total, abiertos, por dispositivo y los últimos casos); «Sin registrar» no
--   cuenta como persona ni como olvido, pero sí como uso del dispositivo. La acción `sin_registro` (con PIN) da el mismo bloque con más casos.
-- · «Sin registrar» es un nombre reservado: no se puede dar de alta una persona con ese nombre.
--
-- Requiere 001, 003, 007, 008 y 009. Se puede volver a ejecutar sin romper nada.
-- Hay que volver a desplegar supabase/dispositivos.ts (lleva las acciones nuevas).
-- Para deshacer: 010_deshacer.sql (BORRA los casos) y después volver a ejecutar 007, 008 y 009 en ese orden.
-- ============================================================================

-- ── Tabla de casos ──────────────────────────────────────────────────────────
create table if not exists registro.usos_sin_registro (
  id             bigint generated always as identity primary key,
  ts             timestamptz not null default now(),        -- cuándo se avisó (y desde cuándo figura «Sin registrar»)
  dispositivo_id uuid not null references registro.dispositivos (id),
  dispositivo    text not null,
  grupo          text,
  por            text not null,                              -- quién avisa
  cree           text,                                       -- quién cree que es (libre)
  nota           text,
  antes          text,                                       -- quién figuraba con él antes (si lo tenía alguien)
  cerrado_ts     timestamptz,
  cierre         text check (cierre in ('devuelto', 'asignado')),
  cierre_a       text,                                       -- si se asignó: a quién
  cierre_por     text,                                       -- quién lo cerró
  avisado_ts     timestamptz                                 -- cuándo se reclamó para el correo a Pedro (nulo = pendiente)
);
create index if not exists usos_sr_ts on registro.usos_sin_registro (ts desc);
create unique index if not exists usos_sr_abierto_uk on registro.usos_sin_registro (dispositivo_id) where cerrado_ts is null;
create index if not exists usos_sr_pend on registro.usos_sin_registro (id) where avisado_ts is null;
alter table registro.usos_sin_registro enable row level security;

-- nombre reservado (solo vale para altas nuevas: no revisa las personas que ya había)
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'personas_nombre_reservado_ck') then
    alter table registro.personas add constraint personas_nombre_reservado_ck
      check (lower(btrim(nombre)) <> 'sin registrar') not valid;
  end if;
end $$;

-- ── Cierre automático del caso ──────────────────────────────────────────────
create or replace function registro.trg_cerrar_sin_registro() returns trigger
language plpgsql security definer set search_path = registro, pg_temp as $$
declare v_por text; v_ts timestamptz;
begin
  if old.tiene = 'Sin registrar' and new.tiene is distinct from old.tiene then
    select coalesce(m.por, m.persona), m.ts into v_por, v_ts
      from registro.movimientos m where m.dispositivo_id = new.id order by m.id desc limit 1;
    update registro.usos_sin_registro
       set cerrado_ts = greatest(ts, coalesce(new.desde, v_ts, clock_timestamp())),
           cierre     = case when new.tiene is null then 'devuelto' else 'asignado' end,
           cierre_a   = new.tiene,
           cierre_por = v_por
     where dispositivo_id = new.id and cerrado_ts is null;
  end if;
  return null;
end $$;

drop trigger if exists cerrar_sin_registro on registro.dispositivos;
create trigger cerrar_sin_registro after update of tiene on registro.dispositivos
  for each row execute function registro.trg_cerrar_sin_registro();

-- ── Bloque de casos para estadísticas y para Centinela ──────────────────────
-- p_desde: desde cuándo se cuentan; p_max: cuántos casos se listan (los más recientes primero).
create or replace function registro.sr_resumen(p_desde timestamptz, p_max int) returns jsonb
language sql stable security definer set search_path = registro, pg_temp as $$
  select jsonb_build_object(
    'total',    (select count(*)::int from registro.usos_sin_registro where ts >= p_desde),
    'abiertos', (select count(*)::int from registro.usos_sin_registro where cerrado_ts is null),
    'pendientes_aviso', (select count(*)::int from registro.usos_sin_registro where avisado_ts is null and ts > now() - interval '7 days'),
    'por_dispositivo', coalesce((
      select jsonb_agg(jsonb_build_object('dispositivo', x.dispositivo, 'veces', x.n) order by x.n desc, x.dispositivo)
        from (select dispositivo, count(*)::int as n from registro.usos_sin_registro where ts >= p_desde
               group by dispositivo order by count(*) desc, dispositivo limit 10) x), '[]'::jsonb),
    'casos', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', u.id, 'ts', u.ts, 'dispositivo_id', u.dispositivo_id, 'dispositivo', u.dispositivo, 'grupo', u.grupo,
               'por', u.por, 'cree', u.cree, 'nota', u.nota, 'antes', u.antes,
               'abierto', u.cerrado_ts is null, 'cerrado_ts', u.cerrado_ts, 'cierre', u.cierre, 'cierre_a', u.cierre_a, 'cierre_por', u.cierre_por,
               'avisado', u.avisado_ts is not null,
               'minutos', greatest(round(extract(epoch from (coalesce(u.cerrado_ts, now()) - u.ts)) / 60)::int, 0))
             order by u.ts desc, u.id desc)
        from (select * from registro.usos_sin_registro where ts >= p_desde order by ts desc, id desc limit greatest(p_max, 1)) u), '[]'::jsonb)
  );
$$;

-- ── Estado: trae los casos abiertos y cuántos faltan por avisar ─────────────
create or replace function registro.estado() returns jsonb
language sql stable security definer set search_path = registro, pg_temp as $$
  select jsonb_build_object(
    'ok', true,
    'ahora', now(),
    'con_pin', coalesce((select pin_hash is not null from registro.config where id = 1), false),
    'dispositivos', coalesce((
      select jsonb_agg(jsonb_build_object('id', d.id, 'nombre', d.nombre, 'grupo', d.grupo, 'serie', d.serie,
                                          'activo', d.activo, 'tiene', d.tiene, 'desde', d.desde,
                                          'fuera', d.fuera, 'fuera_motivo', d.fuera_motivo, 'fuera_desde', d.fuera_desde,
                                          'estado', d.estado, 'estado_nota', d.estado_nota, 'estado_desde', d.estado_desde, 'estado_por', d.estado_por,
                                          'enlazado', d.origen is not null,
                                          'pendiente_cs', exists (select 1 from registro.cambios_estado c
                                                                   where c.dispositivo_id = d.id and c.fuente = 'anubis' and not c.aplicado))
                       order by d.activo desc, d.grupo, d.orden, d.nombre)
        from registro.dispositivos d), '[]'::jsonb),
    'personas', coalesce((
      select jsonb_agg(jsonb_build_object('id', p.id, 'nombre', p.nombre, 'grupo', p.grupo, 'activo', p.activo)
                       order by p.activo desc, case p.grupo when 'Jefe' then 0 when 'Operario' then 1 else 2 end, p.nombre)
        from registro.personas p), '[]'::jsonb),
    'avisos', coalesce((
      select jsonb_agg(jsonb_build_object('id', v.id, 'dispositivo_id', v.dispositivo_id, 'dispositivo', v.dispositivo,
                                          'texto', v.texto, 'por', v.por, 'ts', v.ts)
                       order by v.ts desc)
        from registro.avisos v where not v.resuelto), '[]'::jsonb),
    'sin_registro', coalesce((
      select jsonb_agg(jsonb_build_object('id', s.id, 'dispositivo_id', s.dispositivo_id, 'por', s.por, 'cree', s.cree, 'nota', s.nota, 'antes', s.antes, 'ts', s.ts)
                       order by s.ts)
        from registro.usos_sin_registro s where s.cerrado_ts is null), '[]'::jsonb),
    'sin_registro_pend', (select count(*)::int from registro.usos_sin_registro s where s.avisado_ts is null and s.ts > now() - interval '7 days')
  );
$$;

-- ── Registrar un uso sin registro (pulsación larga) ─────────────────────────
-- args: dispositivo_id, persona (quién avisa, de la lista), cree (quién cree que es; opcional, 60), nota (opcional, 200),
--       tiene (quién lo tenía en la pantalla de quien avisa; vacío = libre. Si ya no coincide se rechaza con «cambio»).
create or replace function registro.a_uso_sin_registro(a jsonb) returns jsonb
language plpgsql security definer set search_path = registro, pg_temp as $$
declare
  d       registro.dispositivos%rowtype;
  v_por   text;
  v_cree  text := nullif(left(btrim(coalesce(a->>'cree', '')), 60), '');
  v_nota  text := nullif(left(btrim(coalesce(a->>'nota', '')), 200), '');
  v_esp   text := btrim(coalesce(a->>'tiene', ''));
  v_ahora timestamptz;
begin
  select nombre into v_por from registro.personas
   where activo and lower(btrim(nombre)) = lower(btrim(coalesce(a->>'persona', '')));
  if not found then raise exception 'Elige quién eres (la persona tiene que estar en la lista de Ajustes).'; end if;

  select * into d from registro.dispositivos
   where id = (a->>'dispositivo_id')::uuid and activo for update;
  if not found then raise exception 'No encuentro ese dispositivo.'; end if;

  if d.tiene = 'Sin registrar' then
    return registro.estado() || jsonb_build_object('ya', true);       -- ya estaba anotado como uso sin registro
  end if;
  if lower(coalesce(d.tiene, '')) <> lower(v_esp) then
    return registro.estado() || jsonb_build_object('ok', false, 'codigo', 'cambio', 'tiene', d.tiene,
             'error', case when d.tiene is null then 'Ahora está libre: la pantalla estaba desfasada. Vuelve a intentarlo.'
                           else 'Ahora lo tiene ' || d.tiene || ': la pantalla estaba desfasada. Vuelve a intentarlo.' end);
  end if;

  v_ahora := registro.ts_movimiento('{}'::jsonb, d.id);
  if d.tiene is not null then
    insert into registro.movimientos (ts, dispositivo_id, dispositivo, persona, accion, nota, por, automatico, desde)
    values (v_ahora, d.id, d.nombre, d.tiene, 'dejar', 'Pasa a Sin registrar', v_por, true, d.desde);
  end if;
  insert into registro.movimientos (ts, dispositivo_id, dispositivo, persona, accion, nota, por)
  values (v_ahora, d.id, d.nombre, 'Sin registrar', 'coger',
          nullif(concat_ws(' · ', case when v_cree is not null then 'Cree que es: ' || v_cree end, v_nota), ''), v_por);
  update registro.dispositivos set tiene = 'Sin registrar', desde = v_ahora where id = d.id;
  insert into registro.usos_sin_registro (ts, dispositivo_id, dispositivo, grupo, por, cree, nota, antes)
  values (v_ahora, d.id, d.nombre, d.grupo, v_por, v_cree, v_nota, d.tiene);
  return registro.estado();
end $$;

-- ── Casos de un periodo (con PIN: lo usa Centinela y las estadísticas) ──────
-- args: dias (1 a 365; por defecto 30), limite (1 a 100; por defecto 60)
create or replace function registro.a_sin_registro(a jsonb) returns jsonb
language plpgsql stable security definer set search_path = registro, pg_temp as $$
declare
  v_dias  int := least(greatest(coalesce((a->>'dias')::int, 30), 1), 365);
  v_lim   int := least(greatest(coalesce((a->>'limite')::int, 60), 1), 100);
  v_desde timestamptz := (date_trunc('day', now() at time zone 'Europe/Madrid') - make_interval(days => v_dias - 1)) at time zone 'Europe/Madrid';
begin
  return jsonb_build_object('ok', true, 'dias', v_dias, 'desde', v_desde) || registro.sr_resumen(v_desde, v_lim);
end $$;

-- ── Avisar a Pedro: reclamar los casos pendientes / deshacer la marca (con PIN: lo usa Centinela) ────────
-- args: modo = 'reclamar' (marca como avisados los casos pendientes de los últimos 7 días y los devuelve; hasta 20)
--             | 'liberar' (ids: quita la marca a esos casos, p. ej. porque el correo falló)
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
             'por', u.por, 'cree', u.cree, 'nota', u.nota, 'antes', u.antes,
             'abierto', u.cerrado_ts is null, 'cerrado_ts', u.cerrado_ts, 'cierre', u.cierre, 'cierre_a', u.cierre_a, 'cierre_por', u.cierre_por,
             'veces_dispositivo_30d', (select count(*)::int from registro.usos_sin_registro z where z.dispositivo_id = u.dispositivo_id and z.ts >= now() - interval '30 days'),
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

-- ── Estadísticas: igual que en 007 + bloque `sin_registro`; «Sin registrar» no cuenta como persona ni como olvido ──
create or replace function registro.a_estadisticas(a jsonb) returns jsonb
language plpgsql stable security definer set search_path = registro, pg_temp as $$
declare
  v_dias  int := least(greatest(coalesce((a->>'dias')::int, 30), 1), 365);
  v_desde timestamptz;
  v_res   jsonb;
begin
  v_desde := (date_trunc('day', now() at time zone 'Europe/Madrid') - make_interval(days => v_dias - 1)) at time zone 'Europe/Madrid';
  with usos as (
    select m.persona, m.dispositivo_id, m.dispositivo, m.ts, m.desde, m.automatico, m.nota,
           greatest(round(extract(epoch from (m.ts - m.desde)) / 60)::int, 0) as minutos
      from registro.movimientos m
     where m.accion = 'dejar' and m.desde is not null and m.ts >= v_desde
  ), por_persona as (
    select persona, count(*)::int as usos, sum(minutos)::int as minutos, (count(*) filter (where minutos >= 480))::int as olvidos
      from usos where persona <> 'Sin registrar'
     group by persona order by count(*) desc, sum(minutos) desc, persona limit 15
  ), por_disp as (
    select d.id, d.nombre, d.grupo,
           coalesce(u.usos, 0) as usos, coalesce(u.minutos, 0) as minutos, coalesce(u.olvidos, 0) as olvidos,
           (select max(m.ts) from registro.movimientos m where m.dispositivo_id = d.id and m.accion = 'coger') as ultimo
      from registro.dispositivos d
      left join (select dispositivo_id, count(*)::int as usos, sum(minutos)::int as minutos,
                        (count(*) filter (where minutos >= 480 and persona <> 'Sin registrar'))::int as olvidos
                   from usos group by dispositivo_id) u on u.dispositivo_id = d.id
     where d.activo
  ), horas as (
    select extract(hour from (m.ts at time zone 'Europe/Madrid'))::int as h, count(*)::int as n
      from registro.movimientos m where m.accion = 'coger' and m.ts >= v_desde group by 1
  )
  select jsonb_build_object(
    'ok', true, 'dias', v_dias, 'desde', v_desde,
    'resumen', jsonb_build_object(
      'usos', (select count(*) from usos),
      'minutos', coalesce((select sum(minutos) from usos), 0),
      'media_min', coalesce((select round(avg(minutos))::int from usos), 0),
      'olvidos', (select count(*) from usos where minutos >= 480 and persona <> 'Sin registrar'),
      'traspasos', (select count(*) from usos where automatico and nota like 'Pasa a %'),
      'en_uso_ahora', (select count(*) from registro.dispositivos where activo and tiene is not null),
      'fuera_ahora', (select count(*) from registro.dispositivos where activo and fuera),
      'paradas', (select count(*) from registro.fuera_log where accion = 'fuera' and ts >= v_desde)
    ),
    'personas', coalesce((select jsonb_agg(to_jsonb(p) order by p.usos desc, p.minutos desc, p.persona) from por_persona p), '[]'::jsonb),
    'dispositivos', coalesce((select jsonb_agg(jsonb_build_object(
        'id', p.id, 'nombre', p.nombre, 'grupo', p.grupo, 'usos', p.usos, 'minutos', p.minutos, 'olvidos', p.olvidos,
        'ultimo', p.ultimo,
        'dias_sin_uso', case when p.ultimo is null then null else floor(extract(epoch from (now() - p.ultimo)) / 86400)::int end)
        order by p.usos desc, p.minutos desc, p.nombre) from por_disp p), '[]'::jsonb),
    'olvidos', coalesce((select jsonb_agg(jsonb_build_object(
        'dispositivo', o.dispositivo, 'persona', o.persona, 'desde', o.desde, 'ts', o.ts, 'minutos', o.minutos)
        order by o.ts desc)
      from (select * from usos where minutos >= 480 and persona <> 'Sin registrar' order by ts desc limit 15) o), '[]'::jsonb),
    'por_hora', (select jsonb_agg(coalesce((select n from horas where horas.h = g), 0) order by g) from generate_series(0, 23) g),
    'sin_registro', registro.sr_resumen(v_desde, 15)
  ) into v_res;
  return v_res;
end $$;

-- ── La única puerta: igual que en 009 + `uso_sin_registro` (sin PIN), `sin_registro` y `aviso_sin_registro` (con PIN) ──
create or replace function public.rd_accion(p_clave text, p_accion text, p_args jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = registro, extensions, public, pg_temp as $$
declare v_cod text; v_args jsonb := coalesce(p_args, '{}'::jsonb); v_res jsonb;
begin
  v_cod := registro.comprobar_clave(p_clave);
  if v_cod is not null then
    return jsonb_build_object('ok', false, 'codigo', v_cod, 'error',
      case v_cod when 'bloqueado' then 'Demasiados intentos. Espera unos minutos.'
                 when 'sin_clave' then 'Todavía no hay clave configurada.'
                 else 'Clave no válida.' end);
  end if;

  if p_accion = any (array['comprobar_pin', 'historial', 'exportar', 'avisos', 'resolver_aviso',
                           'estadisticas', 'sync_centinela', 'sin_registro', 'aviso_sin_registro',
                           'guardar_dispositivo', 'archivar_dispositivo', 'importar_dispositivos',
                           'guardar_persona', 'archivar_persona', 'importar_personas',
                           'cambiar_clave', 'cambiar_pin']) then
    v_cod := registro.comprobar_pin(case when jsonb_typeof(v_args->'pin') = 'string' then v_args->>'pin' end);
    if v_cod is not null then
      return jsonb_build_object('ok', false, 'codigo', 'pin', 'bloqueado', v_cod = 'bloqueado_pin', 'error',
        case v_cod when 'bloqueado_pin' then 'Demasiados intentos con el PIN. Espera 10 minutos.'
                   else 'PIN no válido.' end);
    end if;
  end if;

  begin
    v_res := case p_accion
      when 'comprobar'             then jsonb_build_object('ok', true)
      when 'comprobar_pin'         then jsonb_build_object('ok', true)
      when 'estado'                then registro.estado()
      when 'coger'                 then registro.a_coger(v_args)
      when 'dejar'                 then registro.a_dejar(v_args)
      when 'pasar'                 then registro.a_pasar(v_args)
      when 'avisar'                then registro.a_avisar(v_args)
      when 'avisos'                then registro.a_avisos(v_args)
      when 'resolver_aviso'        then registro.a_resolver_aviso(v_args)
      when 'fuera_servicio'        then registro.a_fuera_servicio(v_args)
      when 'cambiar_estado'        then registro.a_cambiar_estado(v_args)
      when 'uso_sin_registro'      then registro.a_uso_sin_registro(v_args)
      when 'sin_registro'          then registro.a_sin_registro(v_args)
      when 'aviso_sin_registro'    then registro.a_aviso_sin_registro(v_args)
      when 'sync_centinela'        then registro.a_sync_centinela(v_args)
      when 'estadisticas'          then registro.a_estadisticas(v_args)
      when 'historial'             then registro.a_historial(v_args, 200)
      when 'exportar'              then registro.a_historial(v_args, 5000)
      when 'guardar_dispositivo'   then registro.a_guardar_dispositivo(v_args)
      when 'archivar_dispositivo'  then registro.a_archivar_dispositivo(v_args)
      when 'importar_dispositivos' then registro.a_importar_dispositivos(v_args)
      when 'guardar_persona'       then registro.a_guardar_persona(v_args)
      when 'archivar_persona'      then registro.a_archivar_persona(v_args)
      when 'importar_personas'     then registro.a_importar_personas(v_args)
      when 'cambiar_clave'         then registro.a_cambiar_clave(v_args)
      when 'cambiar_pin'           then registro.a_cambiar_pin(v_args)
      else null end;
    if v_res is null then
      return jsonb_build_object('ok', false, 'codigo', 'accion', 'error', 'Acción desconocida.');
    end if;
    return v_res;
  exception
    when raise_exception then
      return jsonb_build_object('ok', false, 'codigo', 'error', 'error', sqlerrm);
    when invalid_text_representation or invalid_datetime_format or datetime_field_overflow or numeric_value_out_of_range then
      return jsonb_build_object('ok', false, 'codigo', 'error', 'error', 'Datos no válidos.');
    when others then
      return jsonb_build_object('ok', false, 'codigo', 'error', 'error', 'Error inesperado.');
  end;
end $$;

-- ── Permisos: nada público ──────────────────────────────────────────────────
revoke all on schema registro from public, anon, authenticated;
revoke all on all tables    in schema registro from public, anon, authenticated;
revoke all on all functions in schema registro from public, anon, authenticated;
revoke execute on function public.rd_accion(text, text, jsonb) from public, anon, authenticated;
grant  execute on function public.rd_accion(text, text, jsonb) to service_role;
