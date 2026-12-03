-- ============================================================================
-- Incidencias de arrastres (soporte faltante / sobrante / mercancía cruzada).
--
-- Sustituye el trabajo directo en la hoja IncidenciasArrastres: cada incidencia pasa por tres pasos
-- (registrar en Enlaza2 → flete ficticio si hay que expedir → correo a la tienda).
--
-- Todo vive en un esquema propio («incarr») SIN permisos para anon ni authenticated. La única puerta es
-- public.ia_accion(clave, accion, args): comprueba la clave y hace la acción. Solo la puede ejecutar
-- service_role (la llama la función de borde «incidencias-arrastres»). La clave se guarda con hash (bcrypt).
-- Misma idea que el Registro de dispositivos (Anubis).
--
-- Esta migración NO lleva datos ni clave: la clave se pone aparte y el histórico de la hoja se carga con la
-- acción «importar_hoja» (la lanza el script de la hoja, ver ../hoja/EspejoHoja.gs). Re-ejecutable.
-- Para deshacerla: 002_deshacer.sql (borra también las incidencias).
-- ============================================================================

create extension if not exists pgcrypto with schema extensions;
create schema if not exists incarr;

-- ── Tablas ──────────────────────────────────────────────────────────────────
create table if not exists incarr.config (
  id          int primary key default 1 check (id = 1),
  clave_hash  text,
  actualizada timestamptz not null default now()
);
insert into incarr.config (id) values (1) on conflict do nothing;

create table if not exists incarr.fallos (            -- intentos de clave fallidos (límite anti fuerza bruta)
  ts timestamptz not null default now()
);
create index if not exists ia_fallos_ts on incarr.fallos (ts);

create table if not exists incarr.jefes (
  nombre text primary key check (length(btrim(nombre)) between 1 and 40),
  activo boolean not null default true,
  orden  int not null default 0
);
insert into incarr.jefes (nombre, orden) values ('Fran', 1), ('Dani.A', 2), ('Dani.S', 3), ('Sebas', 4)
  on conflict do nothing;

create table if not exists incarr.tipos (
  clave           text primary key check (clave in ('faltante', 'sobrante', 'cruzada')),
  nombre          text not null,
  ruta            text not null default '',            -- «Procedimiento» de la hoja (ruta de Enlaza2); se rellena al importar la hoja
  expedir_defecto boolean not null,
  orden           int not null
);
insert into incarr.tipos (clave, nombre, expedir_defecto, orden) values
  ('faltante', 'Soporte faltante', true, 1),
  ('sobrante', 'Soporte sobrante', false, 2),
  ('cruzada',  'Mercancía cruzada', false, 3)
  on conflict do nothing;

create sequence if not exists incarr.seq_n start 14;       -- la hoja iba por INC-0013 al empezar

create table if not exists incarr.incidencias (
  id              bigint generated always as identity primary key,
  n               int unique,                              -- numeración de la web (vacío en las importadas de la hoja)
  codigo          text not null,                           -- INC-0014; las importadas conservan el de la hoja
  origen          text not null default 'web' check (origen in ('web', 'hoja')),
  creada          timestamptz not null default now(),
  fecha           date not null default ((now() at time zone 'Europe/Madrid')::date),
  jefe            text not null,
  tienda          text not null check (tienda in ('Málaga', 'Marbella', 'Mijas', 'Otros')),
  tipo            text not null references incarr.tipos (clave),
  plataforma      text not null check (plataforma in ('Valencia', 'Torija', 'Otros')),
  pedidos         text[] not null check (cardinality(pedidos) between 1 and 20),
  flete           text not null default '' check (flete ~ '^[0-9]{0,12}$'),
  sscc            text[] not null default '{}',
  fotos_url       text not null default '' check (length(fotos_url) <= 500),
  comentario      text not null default '' check (length(comentario) <= 2000),
  inc_registrada  boolean not null default false,
  n_inc           text not null default '' check (length(n_inc) <= 60),
  hay_que_expedir boolean,                                 -- vacío = sin decidir
  flete_fict      text not null default '' check (length(flete_fict) <= 40),
  fecha_correo    date,
  huella          text unique,                             -- evita duplicar filas al volver a importar la hoja
  espejo          text not null default 'pendiente' check (espejo in ('pendiente', 'hecho', 'omitido')),
  espejo_ts       timestamptz,
  actualizada     timestamptz not null default clock_timestamp()
);
create index if not exists ia_inc_fecha on incarr.incidencias (fecha desc, creada desc, id desc);
create index if not exists ia_inc_espejo on incarr.incidencias (actualizada) where espejo = 'pendiente';

create table if not exists incarr.historial (
  id            bigint generated always as identity primary key,
  incidencia_id bigint not null references incarr.incidencias (id) on delete cascade,
  ts            timestamptz not null default now(),
  quien         text not null,
  accion        text not null
);
create index if not exists ia_hist_inc on incarr.historial (incidencia_id, ts);

-- ── Ayudas ──────────────────────────────────────────────────────────────────
create or replace function incarr.hoy() returns date
language sql stable as $$ select (now() at time zone 'Europe/Madrid')::date $$;

create or replace function incarr.norm_tienda(p text) returns text
language sql immutable as $$
  select case lower(translate(btrim(coalesce(p, '')), 'áéíóúÁÉÍÓÚ', 'aeiouaeiou'))
    when 'malaga' then 'Málaga' when 'marbella' then 'Marbella' when 'mijas' then 'Mijas' when 'otros' then 'Otros'
    else null end
$$;

create or replace function incarr.norm_plat(p text) returns text
language sql immutable as $$
  select case lower(btrim(coalesce(p, '')))
    when 'valencia' then 'Valencia' when 'torija' then 'Torija' when 'otros' then 'Otros' else null end
$$;

-- «Pedidos» y «SSCC»: lista de textos alfanuméricos (3 a 20 caracteres), sin repetidos
create or replace function incarr.lista(a jsonb, p_max int default 20) returns text[]
language plpgsql immutable set search_path = incarr, pg_temp as $$
declare v text[] := '{}'; x text;
begin
  if a is null or jsonb_typeof(a) = 'null' then return v; end if;
  if jsonb_typeof(a) = 'string' then
    a := to_jsonb(regexp_split_to_array(btrim(a #>> '{}'), '[\s,;·]+'));
  end if;
  if jsonb_typeof(a) <> 'array' then raise exception 'Lista no válida.'; end if;
  for x in select btrim(e) from jsonb_array_elements_text(a) e loop
    if x = '' then continue; end if;
    if x !~ '^[A-Za-z0-9]{3,20}$' then raise exception 'Valor no válido: %', left(x, 24); end if;
    if not (x = any (v)) then v := v || x; end if;
  end loop;
  if cardinality(v) > p_max then raise exception 'Demasiados valores (máximo %).', p_max; end if;
  return v;
end $$;

-- Dónde va cada incidencia: enlaza (falta registrar) · exp (falta flete ficticio) · correo (falta el correo) · ok (cerrada)
create or replace function incarr.estado_de(i incarr.incidencias) returns text
language sql stable as $$
  select case
    when not i.inc_registrada then 'enlaza'
    when not coalesce(i.hay_que_expedir is false or (i.hay_que_expedir is true and i.flete_fict <> ''), false) then 'exp'
    when i.fecha_correo is null then 'correo'
    else 'ok' end
$$;

create or replace function incarr.fila(i incarr.incidencias) returns jsonb
language sql stable set search_path = incarr, pg_temp as $$
  select jsonb_build_object(
    'id', i.id, 'n', i.n, 'codigo', i.codigo, 'origen', i.origen,
    'fecha', to_char(i.fecha, 'YYYY-MM-DD'),
    'hora', to_char(i.creada at time zone 'Europe/Madrid', 'HH24:MI'),
    'jefe', i.jefe, 'tienda', i.tienda, 'tipo', i.tipo, 'plataforma', i.plataforma,
    'pedidos', to_jsonb(i.pedidos), 'flete', i.flete, 'sscc', to_jsonb(i.sscc),
    'fotos', i.fotos_url, 'comentario', i.comentario,
    'inc_registrada', i.inc_registrada, 'n_inc', i.n_inc,
    'expedir', i.hay_que_expedir, 'flete_fict', i.flete_fict,
    'fecha_correo', to_char(i.fecha_correo, 'YYYY-MM-DD'),
    'espejo', i.espejo, 'actualizada', i.actualizada,
    'estado', incarr.estado_de(i))
$$;

-- null = clave correcta; si no, el motivo del rechazo
create or replace function incarr.comprobar_clave(p_clave text) returns text
language plpgsql security definer set search_path = incarr, extensions, pg_temp as $$
declare v_hash text; v_fallos int;
begin
  select clave_hash into v_hash from incarr.config where id = 1;
  if v_hash is null then return 'sin_clave'; end if;
  select count(*) into v_fallos from incarr.fallos where ts > now() - interval '10 minutes';
  if v_fallos >= 50 then return 'bloqueado'; end if;
  if p_clave is null or p_clave = '' or length(p_clave) > 200 or crypt(p_clave, v_hash) <> v_hash then
    insert into incarr.fallos default values;
    delete from incarr.fallos where ts < now() - interval '1 day';
    return 'clave';
  end if;
  return null;
end $$;

-- Quién hace la acción: uno de los jefes activos de la lista
create or replace function incarr.quien(a jsonb) returns text
language plpgsql stable security definer set search_path = incarr, pg_temp as $$
declare v text;
begin
  select nombre into v from incarr.jefes where activo and lower(nombre) = lower(btrim(coalesce(a->>'jefe', '')));
  if v is null then raise exception 'Elige quién eres.'; end if;
  return v;
end $$;

create or replace function incarr.cargar(a jsonb) returns incarr.incidencias
language plpgsql security definer set search_path = incarr, pg_temp as $$
declare v incarr.incidencias;
begin
  select * into v from incarr.incidencias where id = (a->>'id')::bigint for update;
  if not found then raise exception 'No existe esa incidencia.'; end if;
  return v;
end $$;

-- Apunta el cambio en el historial y deja la fila pendiente de copiar a la hoja; devuelve la fila ya al día
create or replace function incarr.toque(p_id bigint, p_quien text, p_accion text) returns jsonb
language plpgsql security definer set search_path = incarr, pg_temp as $$
declare v incarr.incidencias;
begin
  update incarr.incidencias set espejo = 'pendiente', actualizada = clock_timestamp() where id = p_id returning * into v;
  insert into incarr.historial (incidencia_id, quien, accion) values (p_id, p_quien, left(p_accion, 300));
  return jsonb_build_object('ok', true, 'incidencia', incarr.fila(v));
end $$;

-- ── Lo que ve la pantalla al entrar ─────────────────────────────────────────
create or replace function incarr.a_estado() returns jsonb
language sql stable security definer set search_path = incarr, pg_temp as $$
  select jsonb_build_object(
    'ok', true,
    'hoy', to_char(incarr.hoy(), 'YYYY-MM-DD'),
    'jefes', (select coalesce(jsonb_agg(nombre order by orden, nombre), '[]') from incarr.jefes where activo),
    'tipos', (select coalesce(jsonb_agg(jsonb_build_object('clave', clave, 'nombre', nombre, 'ruta', ruta, 'expedir', expedir_defecto) order by orden), '[]') from incarr.tipos),
    'tiendas', jsonb_build_array('Málaga', 'Marbella', 'Mijas', 'Otros'),
    'plataformas', jsonb_build_array('Valencia', 'Torija', 'Otros'),
    'fletes', (select coalesce(jsonb_agg(f order by u desc), '[]') from (
                 select flete as f, max(creada) as u from incarr.incidencias
                  where flete <> '' and length(flete) > 3 and fecha >= incarr.hoy() - 10
                  group by flete order by max(creada) desc limit 6) x),
    'siguiente', (select coalesce(max(n), 13) + 1 from incarr.incidencias),
    'espejo', (select jsonb_build_object('pendientes', count(*) filter (where espejo = 'pendiente'),
                                         'ultima', max(espejo_ts),
                                         'pendiente_desde', min(actualizada) filter (where espejo = 'pendiente'))
                 from incarr.incidencias))
$$;

create or replace function incarr.a_listar(a jsonb) returns jsonb
language plpgsql stable security definer set search_path = incarr, pg_temp as $$
declare v_dias int := least(greatest(coalesce((a->>'dias')::int, 60), 1), 3650); v_desde date; v_filas jsonb; v_total int;
begin
  v_desde := incarr.hoy() - v_dias;
  select count(*) into v_total from incarr.incidencias where fecha >= v_desde;
  select coalesce(jsonb_agg(incarr.fila(i) order by i.fecha desc, i.creada desc, i.id desc), '[]'::jsonb) into v_filas
    from incarr.incidencias i
   where i.id in (select id from incarr.incidencias where fecha >= v_desde order by fecha desc, creada desc, id desc limit 1000);
  return jsonb_build_object('ok', true, 'incidencias', v_filas, 'total', v_total, 'dias', v_dias,
                            'desde', to_char(v_desde, 'YYYY-MM-DD'), 'recortado', v_total > 1000);
end $$;

create or replace function incarr.a_detalle(a jsonb) returns jsonb
language plpgsql stable security definer set search_path = incarr, pg_temp as $$
declare v incarr.incidencias;
begin
  select * into v from incarr.incidencias where id = (a->>'id')::bigint;
  if not found then raise exception 'No existe esa incidencia.'; end if;
  return jsonb_build_object('ok', true, 'incidencia', incarr.fila(v),
    'historial', (select coalesce(jsonb_agg(jsonb_build_object('ts', h.ts, 'quien', h.quien, 'accion', h.accion) order by h.ts, h.id), '[]')
                    from incarr.historial h where h.incidencia_id = v.id));
end $$;

-- ── Crear y los tres pasos ──────────────────────────────────────────────────
create or replace function incarr.a_crear(a jsonb) returns jsonb
language plpgsql security definer set search_path = incarr, pg_temp as $$
declare
  v_q text := incarr.quien(a);
  v_tipo text := lower(btrim(coalesce(a->>'tipo', '')));
  v_tienda text := incarr.norm_tienda(a->>'tienda');
  v_plat text := incarr.norm_plat(a->>'plataforma');
  v_ped text[] := incarr.lista(a->'pedidos', 20);
  v_sscc text[] := incarr.lista(a->'sscc', 20);
  v_flete text := btrim(coalesce(a->>'flete', ''));
  v_fotos text := btrim(coalesce(a->>'fotos', ''));
  v_com text := btrim(coalesce(a->>'comentario', ''));
  v_def boolean; v_exp boolean; v_n int; v_row incarr.incidencias;
begin
  select expedir_defecto into v_def from incarr.tipos where clave = v_tipo;
  if not found then raise exception 'Elige el tipo de incidencia.'; end if;
  if v_tienda is null then raise exception 'Elige la tienda.'; end if;
  if v_plat is null then raise exception 'Elige la plataforma.'; end if;
  if cardinality(v_ped) = 0 then raise exception 'Falta el pedido.'; end if;
  if v_flete !~ '^[0-9]{0,12}$' then raise exception 'El flete son solo números.'; end if;
  if v_fotos <> '' and (length(v_fotos) > 500 or v_fotos !~* '^https://') then raise exception 'El enlace de las fotos no es válido.'; end if;
  if length(v_com) > 2000 then raise exception 'El comentario es demasiado largo.'; end if;
  v_exp := coalesce((a->>'expedir')::boolean, v_def);
  v_n := nextval('incarr.seq_n');
  insert into incarr.incidencias (n, codigo, origen, jefe, tienda, tipo, plataforma, pedidos, flete, sscc, fotos_url, comentario, hay_que_expedir)
    values (v_n, 'INC-' || lpad(v_n::text, 4, '0'), 'web', v_q, v_tienda, v_tipo, v_plat, v_ped, v_flete, v_sscc, v_fotos, v_com, v_exp)
    returning * into v_row;
  insert into incarr.historial (incidencia_id, quien, accion) values (v_row.id, v_q, 'Creada');
  return jsonb_build_object('ok', true, 'incidencia', incarr.fila(v_row));
end $$;

-- Paso 1: registrada en Enlaza2 (con Nº INC o sin él)
create or replace function incarr.a_registrar_inc(a jsonb) returns jsonb
language plpgsql security definer set search_path = incarr, pg_temp as $$
declare v_q text := incarr.quien(a); v incarr.incidencias := incarr.cargar(a); v_n text := btrim(coalesce(a->>'n_inc', ''));
begin
  if length(v_n) > 60 or v_n !~ '^[A-Za-z0-9 ._-]*$' then raise exception 'El Nº INC no es válido.'; end if;
  update incarr.incidencias set inc_registrada = true, n_inc = case when v_n <> '' then upper(v_n) else n_inc end where id = v.id;
  return incarr.toque(v.id, v_q, 'Registrada en Enlaza2' || case when v_n <> '' then ' · ' || upper(v_n) else '' end);
end $$;

-- Paso 2: ¿hay que expedir? (sí / no)
create or replace function incarr.a_expedir(a jsonb) returns jsonb
language plpgsql security definer set search_path = incarr, pg_temp as $$
declare v_q text := incarr.quien(a); v incarr.incidencias := incarr.cargar(a); v_val boolean;
begin
  if a->'valor' is null or jsonb_typeof(a->'valor') <> 'boolean' then raise exception 'Elige sí o no.'; end if;
  v_val := (a->>'valor')::boolean;
  update incarr.incidencias set hay_que_expedir = v_val, flete_fict = case when v_val then flete_fict else '' end where id = v.id;
  return incarr.toque(v.id, v_q, case when v_val then 'Hay que expedir' else 'No hay que expedir' end);
end $$;

-- Paso 2 (si hay que expedir): flete ficticio, o «NO DEJA EXPEDIR»
create or replace function incarr.a_flete_fict(a jsonb) returns jsonb
language plpgsql security definer set search_path = incarr, pg_temp as $$
declare v_q text := incarr.quien(a); v incarr.incidencias := incarr.cargar(a); v_f text := btrim(coalesce(a->>'valor', ''));
begin
  if upper(v_f) = 'NO DEJA EXPEDIR' then v_f := 'NO DEJA EXPEDIR';
  elsif v_f !~ '^[0-9]{3,12}([ ]*[-,/][ ]*[0-9]{3,12})*$' then raise exception 'El flete ficticio son solo números (si son varios, separados por guion).';
  end if;
  update incarr.incidencias set hay_que_expedir = true, flete_fict = v_f where id = v.id;
  return incarr.toque(v.id, v_q, case when v_f = 'NO DEJA EXPEDIR' then 'No deja expedir' else 'Flete ficticio ' || v_f end);
end $$;

-- Paso 3: correo a la tienda (marcar como enviado hoy, o desmarcar con hecho=false)
create or replace function incarr.a_correo(a jsonb) returns jsonb
language plpgsql security definer set search_path = incarr, pg_temp as $$
declare v_q text := incarr.quien(a); v incarr.incidencias := incarr.cargar(a); v_hecho boolean := coalesce((a->>'hecho')::boolean, true);
begin
  update incarr.incidencias set fecha_correo = case when v_hecho then incarr.hoy() else null end where id = v.id;
  return incarr.toque(v.id, v_q, case when v_hecho then 'Correo a tienda enviado' else 'Correo desmarcado' end);
end $$;

-- Corregir un paso: inc · fict · correo
create or replace function incarr.a_deshacer_paso(a jsonb) returns jsonb
language plpgsql security definer set search_path = incarr, pg_temp as $$
declare v_q text := incarr.quien(a); v incarr.incidencias := incarr.cargar(a); v_p text := coalesce(a->>'paso', '');
begin
  if v_p = 'inc' then update incarr.incidencias set inc_registrada = false, n_inc = '' where id = v.id;
  elsif v_p = 'fict' then update incarr.incidencias set flete_fict = '' where id = v.id;
  elsif v_p = 'correo' then update incarr.incidencias set fecha_correo = null where id = v.id;
  else raise exception 'Paso desconocido.';
  end if;
  return incarr.toque(v.id, v_q, 'Paso corregido: ' || case v_p when 'inc' then 'Enlaza2' when 'fict' then 'flete ficticio' else 'correo' end);
end $$;

-- Editar los datos de una incidencia (solo los campos que vengan)
create or replace function incarr.a_editar(a jsonb) returns jsonb
language plpgsql security definer set search_path = incarr, pg_temp as $$
declare v_q text := incarr.quien(a); v incarr.incidencias := incarr.cargar(a);
  v_tienda text := v.tienda; v_plat text := v.plataforma; v_tipo text := v.tipo; v_ped text[] := v.pedidos; v_sscc text[] := v.sscc;
  v_flete text := v.flete; v_fotos text := v.fotos_url; v_com text := v.comentario; v_cam text[] := '{}';
begin
  if a ? 'tienda' then v_tienda := incarr.norm_tienda(a->>'tienda'); if v_tienda is null then raise exception 'Tienda no válida.'; end if; v_cam := array_append(v_cam, 'tienda'); end if;
  if a ? 'plataforma' then v_plat := incarr.norm_plat(a->>'plataforma'); if v_plat is null then raise exception 'Plataforma no válida.'; end if; v_cam := array_append(v_cam, 'plataforma'); end if;
  if a ? 'tipo' then v_tipo := lower(btrim(coalesce(a->>'tipo', ''))); if not exists (select 1 from incarr.tipos where clave = v_tipo) then raise exception 'Tipo no válido.'; end if; v_cam := array_append(v_cam, 'tipo'); end if;
  if a ? 'pedidos' then v_ped := incarr.lista(a->'pedidos', 20); if cardinality(v_ped) = 0 then raise exception 'Falta el pedido.'; end if; v_cam := array_append(v_cam, 'pedido'); end if;
  if a ? 'sscc' then v_sscc := incarr.lista(a->'sscc', 20); v_cam := array_append(v_cam, 'SSCC'); end if;
  if a ? 'flete' then v_flete := btrim(coalesce(a->>'flete', '')); if v_flete !~ '^[0-9]{0,12}$' then raise exception 'El flete son solo números.'; end if; v_cam := array_append(v_cam, 'flete'); end if;
  if a ? 'fotos' then v_fotos := btrim(coalesce(a->>'fotos', '')); if v_fotos <> '' and (length(v_fotos) > 500 or v_fotos !~* '^https://') then raise exception 'El enlace de las fotos no es válido.'; end if; v_cam := array_append(v_cam, 'fotos'); end if;
  if a ? 'comentario' then v_com := btrim(coalesce(a->>'comentario', '')); if length(v_com) > 2000 then raise exception 'El comentario es demasiado largo.'; end if; v_cam := array_append(v_cam, 'comentario'); end if;
  if cardinality(v_cam) = 0 then raise exception 'No hay nada que cambiar.'; end if;
  update incarr.incidencias set tienda = v_tienda, plataforma = v_plat, tipo = v_tipo, pedidos = v_ped, sscc = v_sscc,
    flete = v_flete, fotos_url = v_fotos, comentario = v_com where id = v.id;
  return incarr.toque(v.id, v_q, 'Editada: ' || array_to_string(v_cam, ', '));
end $$;

-- ── Resumen ─────────────────────────────────────────────────────────────────
create or replace function incarr.a_resumen(a jsonb) returns jsonb
language plpgsql stable security definer set search_path = incarr, pg_temp as $$
declare v_dias int := least(greatest(coalesce((a->>'dias')::int, 30), 1), 3650); v_desde date := incarr.hoy() - least(greatest(coalesce((a->>'dias')::int, 30), 1), 3650);
begin
  return (
    with b as (select i.*, incarr.estado_de(i) as est from incarr.incidencias i where i.fecha >= v_desde)
    select jsonb_build_object('ok', true, 'dias', v_dias,
      'total', (select count(*) from b),
      'faltantes', (select count(*) from b where tipo = 'faltante'),
      'cerradas', (select count(*) from b where est = 'ok'),
      'dias_correo', (select round(avg(fecha_correo - fecha)::numeric, 1) from b where fecha_correo is not null),
      'por_tipo', (select coalesce(jsonb_object_agg(t.nombre, x.n), '{}') from (select tipo, count(*) n from b group by tipo) x join incarr.tipos t on t.clave = x.tipo),
      'por_tienda', (select coalesce(jsonb_object_agg(tienda, n), '{}') from (select tienda, count(*) n from b group by tienda) x),
      'por_jefe', (select coalesce(jsonb_object_agg(jefe, n), '{}') from (select jefe, count(*) n from b group by jefe) x),
      'semanas', (select coalesce(jsonb_agg(jsonb_build_object('semana', to_char(s, 'YYYY-MM-DD'), 'n', coalesce(c.n, 0)) order by s), '[]')
                    from generate_series(date_trunc('week', incarr.hoy()::timestamp) - interval '7 weeks', date_trunc('week', incarr.hoy()::timestamp), interval '1 week') s
                    left join (select date_trunc('week', fecha::timestamp) w, count(*) n from incarr.incidencias where fecha >= (incarr.hoy() - 56) group by 1) c on c.w = s)));
end $$;

-- ── Ajustes ─────────────────────────────────────────────────────────────────
create or replace function incarr.a_guardar_tipo(a jsonb) returns jsonb
language plpgsql security definer set search_path = incarr, pg_temp as $$
declare v_clave text := lower(btrim(coalesce(a->>'clave', ''))); v_ruta text := btrim(coalesce(a->>'ruta', ''));
begin
  if not exists (select 1 from incarr.tipos where clave = v_clave) then raise exception 'Tipo no válido.'; end if;
  if length(v_ruta) > 300 then raise exception 'La ruta es demasiado larga.'; end if;
  update incarr.tipos set ruta = v_ruta, expedir_defecto = coalesce((a->>'expedir')::boolean, expedir_defecto) where clave = v_clave;
  return jsonb_build_object('ok', true);
end $$;

create or replace function incarr.a_cambiar_clave(a jsonb) returns jsonb
language plpgsql security definer set search_path = incarr, extensions, pg_temp as $$
declare v_nueva text := coalesce(a->>'nueva', '');
begin
  if length(v_nueva) < 8 or length(v_nueva) > 64 then raise exception 'La clave nueva debe tener entre 8 y 64 caracteres.'; end if;
  update incarr.config set clave_hash = crypt(v_nueva, gen_salt('bf', 10)), actualizada = now() where id = 1;
  delete from incarr.fallos;
  return jsonb_build_object('ok', true);
end $$;

-- ── Hoja: copia hacia la hoja y carga del histórico ─────────────────────────
-- El script de la hoja pregunta qué hay pendiente de copiar, lo escribe y confirma (con la versión que copió: si la
-- incidencia cambió mientras tanto, sigue pendiente).
create or replace function incarr.a_pendientes_espejo(a jsonb) returns jsonb
language sql stable security definer set search_path = incarr, pg_temp as $$
  select jsonb_build_object('ok', true, 'filas', (
    select coalesce(jsonb_agg(incarr.fila(i) || jsonb_build_object('ruta', t.ruta) order by i.actualizada, i.id), '[]')
      from incarr.incidencias i
      join incarr.tipos t on t.clave = i.tipo
     where i.id in (select id from incarr.incidencias where espejo = 'pendiente' order by actualizada, id limit 40)))
$$;

create or replace function incarr.a_confirmar_espejo(a jsonb) returns jsonb
language plpgsql security definer set search_path = incarr, pg_temp as $$
declare v_est text := coalesce(a->>'estado', 'hecho'); v_n int := 0; v_rc int; x jsonb;
begin
  if v_est not in ('hecho', 'omitido') then raise exception 'Estado no válido.'; end if;
  for x in select e from jsonb_array_elements(coalesce(a->'filas', '[]'::jsonb)) e loop
    update incarr.incidencias set espejo = v_est, espejo_ts = now()
     where id = (x->>'id')::bigint and actualizada = (x->>'actualizada')::timestamptz and espejo = 'pendiente';
    get diagnostics v_rc = row_count;
    v_n := v_n + v_rc;
  end loop;
  return jsonb_build_object('ok', true, 'confirmadas', v_n);
end $$;

-- Carga las filas de la hoja (hasta 400 por llamada). Idempotente: una fila ya cargada (misma huella) se salta.
-- No toca la hoja y no deja nada pendiente de copiar (esas filas ya están en la hoja).
create or replace function incarr.a_importar_hoja(a jsonb) returns jsonb
language plpgsql security definer set search_path = incarr, extensions, pg_temp as $$
declare f jsonb; v_nuevas int := 0; v_dup int := 0; v_malas int := 0;
  v_cod text; v_fecha date; v_hora text; v_ts timestamptz; v_tipo text; v_tienda text; v_plat text; v_ped text[]; v_h text; v_jefe text;
  v_flete text; v_exp text; v_ruta text; v_fict text; v_fc date; v_filas jsonb := coalesce(a->'filas', '[]'::jsonb);
begin
  if jsonb_typeof(v_filas) <> 'array' or jsonb_array_length(v_filas) > 400 then raise exception 'Demasiadas filas (máximo 400 por llamada).'; end if;
  for f in select e from jsonb_array_elements(v_filas) e loop
    begin
      v_cod := btrim(coalesce(f->>'codigo', ''));
      v_fecha := case
        when f->>'fecha' ~ '^\d{4}-\d{2}-\d{2}' then left(f->>'fecha', 10)::date
        when f->>'fecha' ~ '^\d{1,2}/\d{1,2}/\d{4}' then to_date(substring(f->>'fecha' from '^\d{1,2}/\d{1,2}/\d{4}'), 'DD/MM/YYYY')
        else null end;
      v_hora := coalesce(substring(coalesce(f->>'hora', '') from '^\d{1,2}:\d{2}'), '12:00');
      v_tipo := case lower(btrim(coalesce(f->>'tipo', '')))
        when 'soporte faltante' then 'faltante' when 'soporte sobrante' then 'sobrante' when 'mercancía cruzada' then 'cruzada' when 'mercancia cruzada' then 'cruzada' else null end;
      v_tienda := coalesce(incarr.norm_tienda(f->>'tienda'), 'Otros');
      v_plat := coalesce(incarr.norm_plat(f->>'plataforma'), 'Otros');
      v_jefe := left(btrim(coalesce(nullif(btrim(f->>'jefe'), ''), 'Sin indicar')), 40);
      v_ped := coalesce((select array_agg(t order by o) from (
                 select t, min(o) as o from unnest(regexp_split_to_array(coalesce(f->>'pedido', ''), '[^A-Za-z0-9]+')) with ordinality u(t, o)
                  where t ~ '^[A-Za-z0-9]{3,20}$' group by t) z), '{}'::text[]);
      if v_cod = '' or v_fecha is null or v_tipo is null or cardinality(v_ped) = 0 then v_malas := v_malas + 1; continue; end if;
      v_flete := case when coalesce(f->>'flete', '') ~ '^\d{2,12}$' then f->>'flete' else '' end;      -- «1» o vacío = sin flete
      v_exp := lower(btrim(coalesce(f->>'expedir', '')));
      v_fict := left(btrim(coalesce(f->>'flete_fict', '')), 40);
      v_fc := case
        when f->>'fecha_correo' ~ '^\d{4}-\d{2}-\d{2}' then left(f->>'fecha_correo', 10)::date
        when f->>'fecha_correo' ~ '^\d{1,2}/\d{1,2}/\d{4}' then to_date(substring(f->>'fecha_correo' from '^\d{1,2}/\d{1,2}/\d{4}'), 'DD/MM/YYYY')
        else null end;
      v_h := md5(v_cod || '|' || v_fecha::text || '|' || array_to_string(v_ped, '-') || '|' || v_tipo || '|' || v_tienda || '|' || v_jefe);
      v_ts := (v_fecha::text || ' ' || v_hora)::timestamp at time zone 'Europe/Madrid';
      insert into incarr.incidencias (codigo, origen, creada, fecha, jefe, tienda, tipo, plataforma, pedidos, flete, fotos_url, comentario,
                                      inc_registrada, n_inc, hay_que_expedir, flete_fict, fecha_correo, huella, espejo, espejo_ts, actualizada)
        values (left(v_cod, 20), 'hoja', v_ts, v_fecha, v_jefe, v_tienda, v_tipo, v_plat, v_ped, v_flete,
                case when coalesce(f->>'fotos', '') ~* '^https://' and length(f->>'fotos') <= 500 then f->>'fotos' else '' end,
                left(btrim(coalesce(f->>'comentario', '')), 2000),
                coalesce((f->>'inc_registrada')::boolean, false), left(btrim(coalesce(f->>'n_inc', '')), 60),
                case when v_exp in ('si', 'sí') then true when v_exp = 'no' then false else null end,
                case when upper(v_fict) = 'NO DEJA EXPEDIR' then 'NO DEJA EXPEDIR' else v_fict end,
                v_fc, v_h, 'hecho', now(), clock_timestamp())
        on conflict (huella) do nothing;
      if found then v_nuevas := v_nuevas + 1; else v_dup := v_dup + 1; end if;
      v_ruta := btrim(coalesce(f->>'procedimiento', ''));
      if v_ruta <> '' and v_ruta !~ '(…|\.\.\.)$' then update incarr.tipos set ruta = left(v_ruta, 300) where clave = v_tipo and ruta = ''; end if;
    exception when others then v_malas := v_malas + 1;
    end;
  end loop;
  return jsonb_build_object('ok', true, 'nuevas', v_nuevas, 'repetidas', v_dup, 'descartadas', v_malas);
end $$;

-- ── La única puerta ─────────────────────────────────────────────────────────
create or replace function public.ia_accion(p_clave text, p_accion text, p_args jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer set search_path = incarr, extensions, public, pg_temp as $$
declare v_cod text; v_args jsonb := coalesce(p_args, '{}'::jsonb); v_res jsonb;
begin
  v_cod := incarr.comprobar_clave(p_clave);
  if v_cod is not null then
    return jsonb_build_object('ok', false, 'codigo', v_cod, 'error',
      case v_cod when 'bloqueado' then 'Demasiados intentos. Espera unos minutos.'
                 when 'sin_clave' then 'Todavía no hay clave configurada.'
                 else 'Clave no válida.' end);
  end if;

  begin
    v_res := case p_accion
      when 'comprobar'         then jsonb_build_object('ok', true)
      when 'estado'            then incarr.a_estado()
      when 'listar'            then incarr.a_listar(v_args)
      when 'detalle'           then incarr.a_detalle(v_args)
      when 'crear'             then incarr.a_crear(v_args)
      when 'registrar_inc'     then incarr.a_registrar_inc(v_args)
      when 'expedir'           then incarr.a_expedir(v_args)
      when 'flete_fict'        then incarr.a_flete_fict(v_args)
      when 'correo'            then incarr.a_correo(v_args)
      when 'deshacer_paso'     then incarr.a_deshacer_paso(v_args)
      when 'editar'            then incarr.a_editar(v_args)
      when 'resumen'           then incarr.a_resumen(v_args)
      when 'guardar_tipo'      then incarr.a_guardar_tipo(v_args)
      when 'pendientes_espejo' then incarr.a_pendientes_espejo(v_args)
      when 'confirmar_espejo'  then incarr.a_confirmar_espejo(v_args)
      when 'importar_hoja'     then incarr.a_importar_hoja(v_args)
      when 'cambiar_clave'     then incarr.a_cambiar_clave(v_args)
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
revoke all on schema incarr from public, anon, authenticated;
revoke all on all tables    in schema incarr from public, anon, authenticated;
revoke all on all sequences in schema incarr from public, anon, authenticated;
revoke all on all functions in schema incarr from public, anon, authenticated;
revoke execute on function public.ia_accion(text, text, jsonb) from public, anon, authenticated;
grant  execute on function public.ia_accion(text, text, jsonb) to service_role;
