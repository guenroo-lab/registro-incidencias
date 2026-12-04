-- Pruebas de 012_nombre_desde_centinela.sql sobre una base vacía (nombres genéricos, sin datos reales). Cadena 001 + 003 + 007 + 008 + 009 + 010 + 011 + 012.
-- El estado de partida imita producción: los cuadros ya vinculados con la función de 009 (que ignoraba el nombre) y LUEGO se aplica 012.
-- Uso: createdb prueba && psql -d prueba -v ON_ERROR_STOP=1 -f dispositivos/pruebas/sql_pruebas_nombre_centinela.sql
\set ON_ERROR_STOP on
do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'anon') then create role anon nologin; end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then create role authenticated nologin; end if;
  if not exists (select 1 from pg_roles where rolname = 'service_role') then create role service_role nologin bypassrls; end if;
end $$;
create schema if not exists extensions;
\i dispositivos/sql/001_registro_dispositivos.sql
\i dispositivos/sql/003_pin_y_avisos.sql
\i dispositivos/sql/007_mejoras.sql
\i dispositivos/sql/008_sincronizacion_centinela.sql
\i dispositivos/sql/009_estado_sin_pin_con_razon.sql
\i dispositivos/sql/010_uso_sin_registro.sql
\i dispositivos/sql/011_uso_sin_registro_persona.sql
update registro.config set clave_hash = extensions.crypt('clave-de-prueba-123', extensions.gen_salt('bf', 10)) where id = 1;
do $$ begin
  perform public.rd_accion('clave-de-prueba-123', 'importar_personas', '{"lineas":[{"nombre":"Ana","grupo":"jefe"},{"nombre":"Beto","grupo":"operario"}]}');
  -- #1 y #2: máquinas copiadas de Centinela. «Móvil 3»: creado a mano en Anubis ANTES de la sincronización (su nombre no sigue el patrón de Centinela).
  perform public.rd_accion('clave-de-prueba-123', 'importar_dispositivos',
    '{"lineas":[{"nombre":"#1 Carretilla","grupo":"Máquina","serie":"R14 / AAA111"},{"nombre":"#2 Apilador","grupo":"Máquina","serie":"BBB222"},{"nombre":"Móvil 3","grupo":"móvil","serie":"ZY32M0001"},{"nombre":"Móvil 5","grupo":"móvil","serie":"ZY32M0005"}]}');
end $$;
update registro.config set pin_hash = extensions.crypt('1234', extensions.gen_salt('bf', 10)) where id = 1;
-- estado de producción antes de 012: creados a mano el 19/11 y vinculados con la función de 009 (sin origen_nombre)
update registro.dispositivos set creado = timestamptz '2026-11-19 10:00:00+00';
do $$ declare r jsonb; begin
  r := public.rd_accion('clave-de-prueba-123', 'sync_centinela', jsonb_build_object('pin', '1234', 'items', jsonb_build_array(
        jsonb_build_object('origen', 'maquinaria', 'origen_id', '1', 'nombre', '#1 Carretilla', 'serie', 'R14 / AAA111', 'estado', 'operativo'),
        jsonb_build_object('origen', 'maquinaria', 'origen_id', '2', 'nombre', '#2 Apilador', 'serie', 'BBB222', 'estado', 'operativo'),
        jsonb_build_object('origen', 'dispositivos', 'origen_id', '3', 'nombre', '#3 Móvil Carga/Descarga', 'grupo', 'Móvil / lector', 'serie', 'ZY32M0001', 'estado', 'operativo'),
        jsonb_build_object('origen', 'dispositivos', 'origen_id', '5', 'nombre', '#5 Móvil Recepción', 'grupo', 'Móvil / lector', 'serie', 'ZY32M0005', 'estado', 'operativo'))));
  assert (r->>'ok')::boolean and (r->'resumen'->>'vinculados')::int = 4, 'vinculados antes de 012: ' || r::text;
  assert not (r->'resumen' ? 'renombrados'), 'la función de 009 no sabe de nombres';
  assert (select nombre from registro.dispositivos where origen = 'dispositivos' and origen_id = '3') = 'Móvil 3', '009 no renombra (este es el fallo que arregla 012)';
end $$;

-- 012, dos veces (re-ejecutable)
\i dispositivos/sql/012_nombre_desde_centinela.sql
\i dispositivos/sql/012_nombre_desde_centinela.sql

do $t$
declare r jsonb; c text := 'clave-de-prueba-123'; d1 uuid; d2 uuid; d3 uuid; d5 uuid; x registro.dispositivos%rowtype; ids bigint;
        n_antes int;
begin
  select id into d1 from registro.dispositivos where origen_id = '1' and origen = 'maquinaria';
  select id into d2 from registro.dispositivos where origen_id = '2' and origen = 'maquinaria';
  select id into d3 from registro.dispositivos where origen_id = '3' and origen = 'dispositivos';
  select id into d5 from registro.dispositivos where origen_id = '5' and origen = 'dispositivos';

  -- ── la migración: máquinas con su nombre anotado; lo creado a mano antes de la sincronización, sin anotar ──
  assert (select origen_nombre from registro.dispositivos where id = d1) = '#1 Carretilla', 'las máquinas ya vinculadas quedan con su nombre anotado';
  assert (select origen_nombre from registro.dispositivos where id = d2) = '#2 Apilador', 'idem la 2';
  assert (select origen_nombre from registro.dispositivos where id = d3) is null, 'lo creado a mano antes de la sincronización no se anota todavía';

  -- ── mismo nombre: nada cambia ──
  r := public.rd_accion(c, 'sync_centinela', jsonb_build_object('pin', '1234', 'items', jsonb_build_array(
        jsonb_build_object('origen', 'maquinaria', 'origen_id', '1', 'nombre', '#1 Carretilla', 'serie', 'R14 / AAA111', 'estado', 'operativo'))));
  assert (r->>'ok')::boolean and (r->'resumen'->>'renombrados')::int = 0 and r->'renombrados' = '[]'::jsonb, 'mismo nombre: no renombra: ' || r::text;

  -- ── Centinela renombra una máquina: Anubis la sigue, con la lista de lo cambiado ──
  r := public.rd_accion(c, 'sync_centinela', jsonb_build_object('pin', '1234', 'items', jsonb_build_array(
        jsonb_build_object('origen', 'maquinaria', 'origen_id', '1', 'nombre', '#1 Carretilla Linde', 'serie', 'R14 / AAA111', 'estado', 'operativo'))));
  assert (r->>'ok')::boolean and (r->'resumen'->>'renombrados')::int = 1, 'renombra: ' || r::text;
  assert r->'renombrados'->0->>'antes' = '#1 Carretilla' and r->'renombrados'->0->>'despues' = '#1 Carretilla Linde'
         and r->'renombrados'->0->>'origen' = 'maquinaria' and r->'renombrados'->0->>'origen_id' = '1', 'la lista dice antes y después: ' || (r->'renombrados')::text;
  select * into x from registro.dispositivos where id = d1;
  assert x.nombre = '#1 Carretilla Linde' and x.origen_nombre = '#1 Carretilla Linde', 'nombre y último nombre de Centinela guardados';
  r := public.rd_accion(c, 'estado');
  assert exists (select 1 from jsonb_array_elements(r->'dispositivos') e where (e->>'id')::uuid = d1 and e->>'nombre' = '#1 Carretilla Linde'), 'estado() enseña el nombre nuevo';
  assert not exists (select 1 from jsonb_array_elements(r->'dispositivos') e where e->>'nombre' = '#1 Carretilla'), 'el viejo ya no sale';

  -- ── la misma pasada otra vez: nada ──
  r := public.rd_accion(c, 'sync_centinela', jsonb_build_object('pin', '1234', 'items', jsonb_build_array(
        jsonb_build_object('origen', 'maquinaria', 'origen_id', '1', 'nombre', '#1 Carretilla Linde', 'serie', 'R14 / AAA111', 'estado', 'operativo'))));
  assert (r->'resumen'->>'renombrados')::int = 0 and (r->'resumen'->>'sin_cambio')::int = 1, 'idempotente: ' || r::text;

  -- ── un nombre puesto a mano en Anubis se respeta mientras Centinela no cambie el suyo ──
  r := public.rd_accion(c, 'guardar_dispositivo', jsonb_build_object('pin', '1234', 'id', d1, 'nombre', 'Carretilla del muelle 2', 'grupo', 'Máquina', 'serie', 'R14 / AAA111'));
  assert (r->>'ok')::boolean, 'renombrar en Anubis';
  r := public.rd_accion(c, 'sync_centinela', jsonb_build_object('pin', '1234', 'items', jsonb_build_array(
        jsonb_build_object('origen', 'maquinaria', 'origen_id', '1', 'nombre', '#1 Carretilla Linde', 'serie', 'R14 / AAA111', 'estado', 'operativo'))));
  assert (r->'resumen'->>'renombrados')::int = 0, 'Centinela no cambió el nombre: no pisa lo de Anubis: ' || r::text;
  assert (select nombre from registro.dispositivos where id = d1) = 'Carretilla del muelle 2', 'el nombre de Anubis se queda';
  r := public.rd_accion(c, 'sync_centinela', jsonb_build_object('pin', '1234', 'items', jsonb_build_array(
        jsonb_build_object('origen', 'maquinaria', 'origen_id', '1', 'nombre', '#1 Carretilla Still', 'serie', 'R14 / AAA111', 'estado', 'operativo'))));
  assert (r->'resumen'->>'renombrados')::int = 1 and r->'renombrados'->0->>'antes' = 'Carretilla del muelle 2', 'cuando Centinela lo cambia, sí: ' || r::text;
  assert (select nombre from registro.dispositivos where id = d1) = '#1 Carretilla Still', 'renombrada otra vez';

  -- ── lo creado a mano en Anubis: la primera pasada solo anota; el siguiente cambio de Centinela sí renombra ──
  r := public.rd_accion(c, 'sync_centinela', jsonb_build_object('pin', '1234', 'items', jsonb_build_array(
        jsonb_build_object('origen', 'dispositivos', 'origen_id', '3', 'nombre', '#3 Móvil Carga/Descarga', 'grupo', 'Móvil / lector', 'serie', 'ZY32M0001', 'estado', 'operativo'))));
  assert (r->'resumen'->>'renombrados')::int = 0, 'primera vez: no toca el nombre de Anubis: ' || r::text;
  select * into x from registro.dispositivos where id = d3;
  assert x.nombre = 'Móvil 3' and x.origen_nombre = '#3 Móvil Carga/Descarga', 'se queda «Móvil 3» y se anota lo de Centinela';
  r := public.rd_accion(c, 'sync_centinela', jsonb_build_object('pin', '1234', 'items', jsonb_build_array(
        jsonb_build_object('origen', 'dispositivos', 'origen_id', '3', 'nombre', '#3 PDA 7', 'grupo', 'Móvil / lector', 'serie', 'ZY32M0001', 'estado', 'operativo'))));
  assert (r->'resumen'->>'renombrados')::int = 1 and (select nombre from registro.dispositivos where id = d3) = '#3 PDA 7', 'luego sí sigue a Centinela: ' || r::text;

  -- ── el nombre nuevo ya lo lleva otro cuadro: « (2)» ──
  r := public.rd_accion(c, 'sync_centinela', jsonb_build_object('pin', '1234', 'items', jsonb_build_array(
        jsonb_build_object('origen', 'maquinaria', 'origen_id', '2', 'nombre', 'MÓVIL 5', 'serie', 'BBB222', 'estado', 'operativo'),
        jsonb_build_object('origen', 'dispositivos', 'origen_id', '5', 'nombre', '#5 Móvil Recepción', 'grupo', 'Móvil / lector', 'serie', 'ZY32M0005', 'estado', 'operativo'))));
  assert (r->>'ok')::boolean and (r->'resumen'->>'renombrados')::int = 1, 'choque: ' || r::text;
  assert (select nombre from registro.dispositivos where id = d2) = 'MÓVIL 5 (2)', 'añade (2) si ya existe (sin distinguir mayúsculas): ' || (select nombre from registro.dispositivos where id = d2);
  assert (select origen_nombre from registro.dispositivos where id = d2) = 'MÓVIL 5', 'se anota lo que mandó Centinela, no el «(2)»';
  r := public.rd_accion(c, 'sync_centinela', jsonb_build_object('pin', '1234', 'items', jsonb_build_array(
        jsonb_build_object('origen', 'maquinaria', 'origen_id', '2', 'nombre', 'MÓVIL 5', 'serie', 'BBB222', 'estado', 'operativo'))));
  assert (r->'resumen'->>'renombrados')::int = 0, 'y no vuelve a renombrar cada pasada: ' || r::text;

  -- ── un cambio de estado de Anubis esperando no frena el nombre (el estado de Anubis manda mientras espera) ──
  r := public.rd_accion(c, 'cambiar_estado', jsonb_build_object('dispositivo_id', d5, 'persona', 'Ana', 'estado', 'averiado', 'nota', 'no carga la batería'));
  assert (r->>'ok')::boolean, 'cambiar_estado en Anubis';
  r := public.rd_accion(c, 'sync_centinela', jsonb_build_object('pin', '1234', 'items', jsonb_build_array(
        jsonb_build_object('origen', 'dispositivos', 'origen_id', '5', 'nombre', '#5 Zebra Recepción', 'grupo', 'Móvil / lector', 'serie', 'ZY32M0005', 'estado', 'operativo'))));
  assert (r->'resumen'->>'esperando')::int = 1 and (r->'resumen'->>'renombrados')::int = 1, 'renombra aunque el estado esté esperando: ' || r::text;
  assert r->'pendientes'->0->>'dispositivo' = '#5 Zebra Recepción', 'el cambio pendiente ya lleva el nombre nuevo: ' || (r->'pendientes')::text;
  assert (select estado from registro.dispositivos where id = d5) = 'averiado', 'y el estado de Anubis no se pisa';
  assert (select nombre from registro.dispositivos where id = d5) = '#5 Zebra Recepción', 'nombre nuevo';
  update registro.cambios_estado set aplicado = true where not aplicado;

  -- ── solo cambian mayúsculas: se renombra tal cual, sin chocar consigo mismo ──
  r := public.rd_accion(c, 'sync_centinela', jsonb_build_object('pin', '1234', 'items', jsonb_build_array(
        jsonb_build_object('origen', 'maquinaria', 'origen_id', '1', 'nombre', '#1 CARRETILLA STILL', 'serie', 'R14 / AAA111', 'estado', 'operativo'))));
  assert (r->'resumen'->>'renombrados')::int = 1 and (select nombre from registro.dispositivos where id = d1) = '#1 CARRETILLA STILL', 'cambio solo de mayúsculas: ' || r::text;
  r := public.rd_accion(c, 'sync_centinela', jsonb_build_object('pin', '1234', 'items', jsonb_build_array(
        jsonb_build_object('origen', 'maquinaria', 'origen_id', '1', 'nombre', '#1 Carretilla Still', 'serie', 'R14 / AAA111', 'estado', 'operativo'))));
  assert (r->'resumen'->>'renombrados')::int = 1 and (select nombre from registro.dispositivos where id = d1) = '#1 Carretilla Still', 'y de vuelta: ' || r::text;

  -- ── simular: cuenta lo que haría, no escribe ──
  r := public.rd_accion(c, 'sync_centinela', jsonb_build_object('pin', '1234', 'simular', true, 'items', jsonb_build_array(
        jsonb_build_object('origen', 'maquinaria', 'origen_id', '1', 'nombre', '#1 Carretilla Otra', 'serie', 'R14 / AAA111', 'estado', 'operativo'))));
  assert (r->>'simulado')::boolean and (r->'resumen'->>'renombrados')::int = 1 and r->'renombrados'->0->>'despues' = '#1 Carretilla Otra', 'la simulación cuenta el cambio: ' || r::text;
  select * into x from registro.dispositivos where id = d1;
  assert x.nombre = '#1 Carretilla Still' and x.origen_nombre = '#1 Carretilla Still', 'la simulación no escribe';

  -- ── sin nombre en el item (o vacío): no se toca ──
  r := public.rd_accion(c, 'sync_centinela', jsonb_build_object('pin', '1234', 'items', jsonb_build_array(
        jsonb_build_object('origen', 'maquinaria', 'origen_id', '1', 'serie', 'R14 / AAA111', 'estado', 'operativo'),
        jsonb_build_object('origen', 'maquinaria', 'origen_id', '1', 'nombre', '   ', 'serie', 'R14 / AAA111', 'estado', 'operativo'))));
  assert (r->'resumen'->>'renombrados')::int = 0 and (select nombre from registro.dispositivos where id = d1) = '#1 Carretilla Still', 'sin nombre no se renombra';

  -- ── una alta nueva anota el nombre que mandó Centinela (aunque haya tenido que llevar «(2)») ──
  r := public.rd_accion(c, 'sync_centinela', jsonb_build_object('pin', '1234', 'items', jsonb_build_array(
        jsonb_build_object('origen', 'maquinaria', 'origen_id', '9', 'nombre', '#1 Carretilla Still', 'serie', 'NUEVA9', 'estado', 'operativo'))));
  assert (r->'resumen'->>'creados')::int = 1, 'alta: ' || r::text;
  select * into x from registro.dispositivos where origen = 'maquinaria' and origen_id = '9';
  assert x.nombre = '#1 Carretilla Still (2)' and x.origen_nombre = '#1 Carretilla Still', 'alta con nombre repetido: (2) y anota lo de Centinela';
  r := public.rd_accion(c, 'sync_centinela', jsonb_build_object('pin', '1234', 'items', jsonb_build_array(
        jsonb_build_object('origen', 'maquinaria', 'origen_id', '9', 'nombre', '#1 Carretilla Still', 'serie', 'NUEVA9', 'estado', 'operativo'))));
  assert (r->'resumen'->>'renombrados')::int = 0, 'y la siguiente pasada no la renombra: ' || r::text;

  -- ── el historial conserva el nombre de entonces ──
  perform public.rd_accion(c, 'coger', jsonb_build_object('dispositivo_id', d3, 'persona', 'Beto'));
  r := public.rd_accion(c, 'sync_centinela', jsonb_build_object('pin', '1234', 'items', jsonb_build_array(
        jsonb_build_object('origen', 'dispositivos', 'origen_id', '3', 'nombre', '#3 PDA 8', 'grupo', 'Móvil / lector', 'serie', 'ZY32M0001', 'estado', 'operativo'))));
  assert (r->'resumen'->>'renombrados')::int = 1, 'renombrar uno que está cogido: ' || r::text;
  assert (select tiene from registro.dispositivos where id = d3) = 'Beto' and (select nombre from registro.dispositivos where id = d3) = '#3 PDA 8', 'sigue cogido por Beto y con el nombre nuevo';
  assert exists (select 1 from registro.movimientos where dispositivo_id = d3 and dispositivo = '#3 PDA 7' and accion = 'coger'), 'el movimiento guardó el nombre de cuando se hizo';
  r := public.rd_accion(c, 'historial', jsonb_build_object('pin', '1234', 'dispositivo_id', d3));
  assert (r->>'ok')::boolean and jsonb_array_length(r->'filas') >= 1, 'el historial por dispositivo (por id) sigue encontrándolo tras renombrar';

  -- ── la PIN y la clave siguen mandando ──
  r := public.rd_accion(c, 'sync_centinela', jsonb_build_object('items', '[]'::jsonb));
  assert r->>'codigo' = 'pin', 'sync_centinela sigue pidiendo PIN';

  -- ── permisos: nada público (012 no abre nada) ──
  assert not has_function_privilege('anon', 'registro.a_sync_centinela(jsonb)', 'execute'), 'anon no ejecuta la función';
  assert not has_function_privilege('authenticated', 'registro.a_sync_centinela(jsonb)', 'execute'), 'authenticated tampoco';
  assert not has_function_privilege('anon', 'public.rd_accion(text,text,jsonb)', 'execute'), 'anon no ejecuta rd_accion';
  assert has_function_privilege('service_role', 'public.rd_accion(text,text,jsonb)', 'execute'), 'service_role sí';
  assert not has_table_privilege('anon', 'registro.dispositivos', 'select'), 'anon no lee la tabla';

  -- rd_accion sigue conociendo las acciones de 010/011 (012 no la toca)
  r := public.rd_accion(c, 'sin_registro', jsonb_build_object('pin', '1234'));
  assert coalesce(r->>'codigo', '') <> 'accion', '012 no ha quitado acciones de 010/011: ' || r::text;

  raise notice 'TODO OK (012 · el nombre sigue a Centinela)';
end $t$;

-- ── deshacer: vuelve a la función de 009 y quita la columna; los nombres ya cambiados se quedan ──
\i dispositivos/sql/012_deshacer.sql
do $t$
declare r jsonb; c text := 'clave-de-prueba-123';
begin
  assert not exists (select 1 from information_schema.columns where table_schema = 'registro' and table_name = 'dispositivos' and column_name = 'origen_nombre'), 'columna quitada';
  r := public.rd_accion(c, 'sync_centinela', jsonb_build_object('pin', '1234', 'items', jsonb_build_array(
        jsonb_build_object('origen', 'maquinaria', 'origen_id', '1', 'nombre', '#1 Otro nombre más', 'serie', 'R14 / AAA111', 'estado', 'operativo'))));
  assert (r->>'ok')::boolean and not (r->'resumen' ? 'renombrados'), 'tras deshacer vuelve a ignorar el nombre: ' || r::text;
  assert (select nombre from registro.dispositivos where origen = 'maquinaria' and origen_id = '1') = '#1 Carretilla Still', 'y no lo renombra';
  assert not has_function_privilege('anon', 'registro.a_sync_centinela(jsonb)', 'execute'), 'sin permisos públicos tras deshacer';
  raise notice 'TODO OK (012 deshacer)';
end $t$;
-- y volver a aplicar 012 tras deshacerla funciona
\i dispositivos/sql/012_nombre_desde_centinela.sql
do $t$ begin
  assert exists (select 1 from information_schema.columns where table_schema = 'registro' and table_name = 'dispositivos' and column_name = 'origen_nombre'), 'columna otra vez';
  raise notice 'TODO OK (012 reaplicada)';
end $t$;
