-- Pruebas de 010_uso_sin_registro.sql y 011_uso_sin_registro_persona.sql sobre una base vacía (nombres genéricos, sin datos reales). Cadena completa 001 + 003 + 007 + 008 + 009 + 010 + 011.
-- Las comprobaciones de 010 (sin identificar) corren ya con las funciones de 011; al final, las de la persona identificada.
-- Uso: createdb prueba && psql -d prueba -v ON_ERROR_STOP=1 -f dispositivos/pruebas/sql_pruebas_sin_registro.sql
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
update registro.config set clave_hash = extensions.crypt('clave-de-prueba-123', extensions.gen_salt('bf', 10)) where id = 1;
do $$ begin
  perform public.rd_accion('clave-de-prueba-123', 'importar_personas', '{"lineas":[{"nombre":"Ana","grupo":"jefe"},{"nombre":"Beto","grupo":"operario"},{"nombre":"Carla","grupo":"operario"}]}');
  perform public.rd_accion('clave-de-prueba-123', 'importar_dispositivos',
    '{"lineas":[{"nombre":"#1 Carretilla","grupo":"Máquina","serie":"R14 / AAA111"},{"nombre":"#2 Apilador","grupo":"Máquina","serie":"BBB222"},{"nombre":"Móvil 3","grupo":"móvil","serie":"ZY32M0001"},{"nombre":"Móvil 4","grupo":"móvil","serie":"ZY32M0002"},{"nombre":"Móvil 5","grupo":"móvil"}]}');
end $$;
-- 010, dos veces (re-ejecutable)
\i dispositivos/sql/010_uso_sin_registro.sql
\i dispositivos/sql/010_uso_sin_registro.sql
-- 011, dos veces (re-ejecutable) y encima de 010
\i dispositivos/sql/011_uso_sin_registro_persona.sql
\i dispositivos/sql/011_uso_sin_registro_persona.sql

do $t$
declare r jsonb; c text := 'clave-de-prueba-123'; d1 uuid; d2 uuid; d3 uuid; d4 uuid; d5 uuid; d6 uuid; d7 uuid; x registro.usos_sin_registro%rowtype; n int;
        ids_ jsonb; ahora timestamptz;
begin
  select id into d1 from registro.dispositivos where nombre = '#1 Carretilla';
  select id into d2 from registro.dispositivos where nombre = '#2 Apilador';
  select id into d3 from registro.dispositivos where nombre = 'Móvil 3';
  select id into d4 from registro.dispositivos where nombre = 'Móvil 4';
  select id into d5 from registro.dispositivos where nombre = 'Móvil 5';

  -- ── estado: el contrato anterior sigue y trae los campos nuevos ──
  r := public.rd_accion(c, 'estado');
  assert r ? 'dispositivos' and r ? 'personas' and r ? 'avisos' and r ? 'con_pin', 'el contrato de estado sigue';
  assert r->'sin_registro' = '[]'::jsonb and (r->>'sin_registro_pend')::int = 0, 'sin casos al principio';
  assert (r->'dispositivos'->0) ?& array['estado_por', 'pendiente_cs', 'enlazado'], 'los campos de 009 siguen';

  -- ── nombre reservado ──
  r := public.rd_accion(c, 'guardar_persona', '{"nombre":"Sin registrar","grupo":"Operario"}');
  assert (r->>'ok')::boolean is false, 'no se puede dar de alta una persona «Sin registrar»';
  r := public.rd_accion(c, 'guardar_persona', '{"nombre":"  SIN REGISTRAR ","grupo":"Operario"}');
  assert (r->>'ok')::boolean is false, 'tampoco con otras mayúsculas ni espacios';
  assert not exists (select 1 from registro.personas where lower(btrim(nombre)) = 'sin registrar'), 'no se creó';

  -- ── validaciones ──
  r := public.rd_accion(c, 'uso_sin_registro', jsonb_build_object('dispositivo_id', d1, 'persona', 'Nadie', 'tiene', ''));
  assert (r->>'ok')::boolean is false and r->>'error' like 'Elige quién eres%', 'quien avisa tiene que estar en la lista';
  r := public.rd_accion(c, 'uso_sin_registro', jsonb_build_object('dispositivo_id', gen_random_uuid(), 'persona', 'Ana', 'tiene', ''));
  assert (r->>'ok')::boolean is false and r->>'error' like 'No encuentro%', 'dispositivo inexistente';
  r := public.rd_accion(c, 'uso_sin_registro', jsonb_build_object('dispositivo_id', d1, 'persona', 'Ana', 'tiene', 'Beto'));
  assert (r->>'ok')::boolean is false and r->>'codigo' = 'cambio' and r->>'error' like 'Ahora está libre%', 'pantalla desfasada: estaba libre';
  assert (select count(*) from registro.usos_sin_registro) = 0, 'sin efectos si se rechaza';

  -- ── dispositivo libre: lo coge «Sin registrar» ──
  r := public.rd_accion(c, 'uso_sin_registro', jsonb_build_object('dispositivo_id', d1, 'persona', 'ana', 'tiene', '', 'cree', '  Un chico de la contrata  ', 'nota', 'Sin PDA ni chaleco'));
  assert (r->>'ok')::boolean, 'registrar sobre libre: ' || coalesce(r->>'error', '');
  select * into x from registro.usos_sin_registro where dispositivo_id = d1;
  assert x.por = 'Ana' and x.cree = 'Un chico de la contrata' and x.nota = 'Sin PDA ni chaleco' and x.antes is null and x.cerrado_ts is null and x.avisado_ts is null, 'caso abierto con sus datos';
  assert (select tiene from registro.dispositivos where id = d1) = 'Sin registrar' and (select desde from registro.dispositivos where id = d1) = x.ts, 'queda cogido por «Sin registrar» desde la hora del caso';
  assert (select count(*) from registro.movimientos where dispositivo_id = d1) = 1, 'solo un movimiento (coger)';
  assert (select persona || '|' || accion || '|' || coalesce(por, '') || '|' || coalesce(nota, '') from registro.movimientos where dispositivo_id = d1)
         = 'Sin registrar|coger|Ana|Cree que es: Un chico de la contrata · Sin PDA ni chaleco', 'el movimiento dice quién avisó y qué se sabe';
  assert jsonb_array_length(r->'sin_registro') = 1 and (r->'sin_registro'->0->>'dispositivo_id')::uuid = d1 and (r->>'sin_registro_pend')::int = 1, 'estado trae el caso abierto y 1 pendiente';
  assert (r->'sin_registro'->0->>'cree') = 'Un chico de la contrata', 'estado trae quién cree que es';

  -- repetirlo no duplica el caso
  r := public.rd_accion(c, 'uso_sin_registro', jsonb_build_object('dispositivo_id', d1, 'persona', 'Beto', 'tiene', 'Sin registrar'));
  assert (r->>'ok')::boolean and (r->>'ya')::boolean, 'ya estaba anotado';
  assert (select count(*) from registro.usos_sin_registro where dispositivo_id = d1) = 1, 'un solo caso por dispositivo';

  -- ── cerrar: Dejar → devuelto (cierra quien lo deja) ──
  r := public.rd_accion(c, 'dejar', jsonb_build_object('dispositivo_id', d1, 'persona', 'Carla', 'tiene', 'Sin registrar'));
  assert (r->>'ok')::boolean, 'dejar lo de «Sin registrar»: ' || coalesce(r->>'error', '');
  select * into x from registro.usos_sin_registro where dispositivo_id = d1;
  assert x.cerrado_ts is not null and x.cierre = 'devuelto' and x.cierre_a is null and x.cierre_por = 'Carla' and x.cerrado_ts >= x.ts, 'caso cerrado como devuelto por Carla';
  assert (select tiene from registro.dispositivos where id = d1) is null, 'libre';
  assert (r->'sin_registro' = '[]'::jsonb) and (r->>'sin_registro_pend')::int = 1, 'ya no hay abiertos, pero sigue pendiente de avisar (se cerró antes de que Centinela mirase)';

  -- ── dispositivo cogido por otra persona: se anota que la persona lo deja y lo coge «Sin registrar» ──
  perform public.rd_accion(c, 'coger', jsonb_build_object('dispositivo_id', d3, 'persona', 'Beto'));
  r := public.rd_accion(c, 'uso_sin_registro', jsonb_build_object('dispositivo_id', d3, 'persona', 'Ana', 'tiene', 'Carla'));
  assert (r->>'ok')::boolean is false and r->>'codigo' = 'cambio' and r->>'error' like 'Ahora lo tiene Beto%', 'desfase: lo tiene otra persona';
  r := public.rd_accion(c, 'uso_sin_registro', jsonb_build_object('dispositivo_id', d3, 'persona', 'Ana', 'tiene', 'Beto'));
  assert (r->>'ok')::boolean, 'registrar sobre cogido: ' || coalesce(r->>'error', '');
  select * into x from registro.usos_sin_registro where dispositivo_id = d3;
  assert x.antes = 'Beto' and x.cree is null and x.nota is null and x.por = 'Ana', 'el caso recuerda quién figuraba antes';
  assert (select count(*) from registro.movimientos where dispositivo_id = d3 and accion = 'dejar' and persona = 'Beto' and automatico and nota = 'Pasa a Sin registrar' and por = 'Ana') = 1, 'Beto lo deja (traspaso automático)';
  assert (select persona || '|' || coalesce(nota, '<nada>') from registro.movimientos where dispositivo_id = d3 and accion = 'coger' order by id desc limit 1) = 'Sin registrar|<nada>', 'sin cree ni nota no se inventa texto';
  -- Pasar a una persona → asignado
  r := public.rd_accion(c, 'pasar', jsonb_build_object('dispositivo_id', d3, 'persona', 'Ana', 'para', 'Carla', 'de', 'Sin registrar'));
  assert (r->>'ok')::boolean, 'pasar de «Sin registrar» a Carla: ' || coalesce(r->>'error', '');
  select * into x from registro.usos_sin_registro where dispositivo_id = d3;
  assert x.cierre = 'asignado' and x.cierre_a = 'Carla' and x.cierre_por = 'Ana' and x.cerrado_ts is not null, 'caso cerrado como asignado a Carla por Ana';

  -- Cogerlo yo (forzar) → asignado a quien lo coge
  perform public.rd_accion(c, 'uso_sin_registro', jsonb_build_object('dispositivo_id', d4, 'persona', 'Ana', 'tiene', ''));
  r := public.rd_accion(c, 'coger', jsonb_build_object('dispositivo_id', d4, 'persona', 'Beto', 'forzar', true, 'tiene', 'Sin registrar'));
  assert (r->>'ok')::boolean, 'cogerlo yo: ' || coalesce(r->>'error', '');
  select * into x from registro.usos_sin_registro where dispositivo_id = d4;
  assert x.cierre = 'asignado' and x.cierre_a = 'Beto' and x.cierre_por = 'Beto', 'el que lo coge regulariza el caso';
  assert (select tiene from registro.dispositivos where id = d4) = 'Beto', 'lo tiene Beto';

  -- Baja del dispositivo con un caso abierto → se cierra como devuelto
  perform public.rd_accion(c, 'uso_sin_registro', jsonb_build_object('dispositivo_id', d5, 'persona', 'Carla', 'tiene', ''));
  r := public.rd_accion(c, 'cambiar_estado', jsonb_build_object('dispositivo_id', d5, 'persona', 'Ana', 'estado', 'baja', 'nota', 'Se perdió'));
  assert (r->>'ok')::boolean, 'baja: ' || coalesce(r->>'error', '');
  select * into x from registro.usos_sin_registro where dispositivo_id = d5;
  assert x.cierre = 'devuelto' and x.cerrado_ts is not null, 'una baja cierra el caso';

  -- un dispositivo averiado también puede estar en uso sin registro (la realidad manda)
  perform public.rd_accion(c, 'cambiar_estado', jsonb_build_object('dispositivo_id', d2, 'persona', 'Ana', 'estado', 'averiado', 'nota', 'Frena mal'));
  r := public.rd_accion(c, 'uso_sin_registro', jsonb_build_object('dispositivo_id', d2, 'persona', 'Carla', 'tiene', '', 'cree', 'Dani'));
  assert (r->>'ok')::boolean, 'averiado también se puede anotar: ' || coalesce(r->>'error', '');
  perform public.rd_accion(c, 'dejar', jsonb_build_object('dispositivo_id', d2, 'persona', 'Carla', 'tiene', 'Sin registrar'));

  -- ── un caso nuevo sobre un dispositivo que ya tuvo otro cerrado ──
  r := public.rd_accion(c, 'uso_sin_registro', jsonb_build_object('dispositivo_id', d1, 'persona', 'Beto', 'tiene', ''));
  assert (r->>'ok')::boolean and (select count(*) from registro.usos_sin_registro where dispositivo_id = d1) = 2, 'segundo caso del mismo dispositivo';

  -- ── PIN: con PIN puesto, las acciones de Centinela lo piden; registrar el uso no ──
  update registro.config set pin_hash = extensions.crypt('1234', extensions.gen_salt('bf', 10)) where id = 1;
  r := public.rd_accion(c, 'aviso_sin_registro', jsonb_build_object('modo', 'reclamar'));
  assert r->>'codigo' = 'pin', 'reclamar pide PIN';
  r := public.rd_accion(c, 'sin_registro', '{"dias":30}');
  assert r->>'codigo' = 'pin', 'el listado pide PIN';
  r := public.rd_accion(c, 'uso_sin_registro', jsonb_build_object('dispositivo_id', d1, 'persona', 'Beto', 'tiene', 'Sin registrar'));
  assert (r->>'ok')::boolean, 'registrar no pide PIN';

  -- ── reclamar el aviso: una sola vez por caso, también los ya cerrados ──
  select count(*) into n from registro.usos_sin_registro where avisado_ts is null;
  assert n = 6, 'seis casos pendientes: ' || n;
  r := public.rd_accion(c, 'estado');
  assert (r->>'sin_registro_pend')::int = 6, 'estado cuenta los pendientes';
  r := public.rd_accion(c, 'aviso_sin_registro', jsonb_build_object('pin', '1234', 'modo', 'reclamar'));
  assert (r->>'ok')::boolean and jsonb_array_length(r->'casos') = 6, 'reclama los seis';
  assert (r->'casos'->0->>'id')::bigint < (r->'casos'->5->>'id')::bigint, 'en orden de aviso';
  assert (select count(*) from jsonb_array_elements(r->'casos') e where (e->>'abierto')::boolean) = 1, 'solo uno sigue abierto';
  assert (select (e->>'veces_dispositivo_30d')::int from jsonb_array_elements(r->'casos') e where e->>'dispositivo' = '#1 Carretilla' limit 1) = 2, 'cuenta las veces de ese dispositivo';
  assert (r->'casos'->0->>'veces_total_30d')::int = 6, 'cuenta el total';
  assert (r->'casos'->0) ?& array['id', 'ts', 'dispositivo', 'por', 'cree', 'nota', 'antes', 'abierto', 'cierre', 'cierre_a', 'cierre_por'], 'trae los campos que usa el correo';
  r := public.rd_accion(c, 'aviso_sin_registro', jsonb_build_object('pin', '1234', 'modo', 'reclamar'));
  assert jsonb_array_length(r->'casos') = 0, 'no se reclama dos veces';
  assert (public.rd_accion(c, 'estado')->>'sin_registro_pend')::int = 0, 'ya no queda ninguno pendiente';
  -- liberar (el correo falló): vuelven a estar pendientes y solo esos
  select jsonb_agg(id) into ids_ from (select id from registro.usos_sin_registro order by id limit 2) q;
  r := public.rd_accion(c, 'aviso_sin_registro', jsonb_build_object('pin', '1234', 'modo', 'liberar', 'ids', ids_));
  assert (r->>'ok')::boolean and (select count(*) from registro.usos_sin_registro where avisado_ts is null) = 2, 'liberar deshace la marca de esos dos';
  r := public.rd_accion(c, 'aviso_sin_registro', jsonb_build_object('pin', '1234', 'modo', 'reclamar'));
  assert jsonb_array_length(r->'casos') = 2, 'se vuelven a reclamar';
  r := public.rd_accion(c, 'aviso_sin_registro', jsonb_build_object('pin', '1234', 'modo', 'raro'));
  assert (r->>'ok')::boolean is false, 'modo no válido';
  r := public.rd_accion(c, 'aviso_sin_registro', jsonb_build_object('pin', '1234', 'modo', 'liberar'));
  assert (r->>'ok')::boolean is false, 'liberar sin ids';
  -- lo muy antiguo no se reclama (no se manda un correo de hace semanas)
  update registro.usos_sin_registro set ts = ts - interval '9 days', avisado_ts = null where id = (select min(id) from registro.usos_sin_registro);
  assert (public.rd_accion(c, 'estado')->>'sin_registro_pend')::int = 0, 'un caso de hace 9 días no cuenta como pendiente';
  update registro.usos_sin_registro set ts = ts + interval '9 days' where id = (select min(id) from registro.usos_sin_registro);

  -- ── listado y estadísticas ──
  r := public.rd_accion(c, 'sin_registro', jsonb_build_object('pin', '1234', 'dias', 30));
  assert (r->>'ok')::boolean and (r->>'total')::int = 6 and (r->>'abiertos')::int = 1 and jsonb_array_length(r->'casos') = 6, 'listado: 6 casos, 1 abierto';
  assert (r->'por_dispositivo'->0->>'dispositivo') = '#1 Carretilla' and (r->'por_dispositivo'->0->>'veces')::int = 2, 'por dispositivo: el que más';
  assert (r->'casos'->0->>'ts')::timestamptz >= (r->'casos'->5->>'ts')::timestamptz, 'el más reciente primero';
  r := public.rd_accion(c, 'sin_registro', jsonb_build_object('pin', '1234', 'dias', 30, 'limite', 2));
  assert jsonb_array_length(r->'casos') = 2 and (r->>'total')::int = 6, 'el límite recorta la lista, no el total';
  r := public.rd_accion(c, 'estadisticas', jsonb_build_object('pin', '1234', 'dias', 30));
  assert (r->>'ok')::boolean and r ? 'sin_registro' and r ? 'resumen' and r ? 'personas' and r ? 'por_hora', 'estadísticas: contrato anterior + bloque nuevo';
  assert (r->'sin_registro'->>'total')::int = 6 and (r->'sin_registro'->>'abiertos')::int = 1, 'estadísticas: bloque sin registro';
  assert not exists (select 1 from jsonb_array_elements(r->'personas') p where p->>'persona' = 'Sin registrar'), '«Sin registrar» no sale como persona';
  assert not exists (select 1 from jsonb_array_elements(r->'olvidos') p where p->>'persona' = 'Sin registrar'), 'ni como olvido';
  assert (r->'resumen'->>'usos')::int >= 4, 'sus usos sí cuentan como uso del dispositivo';

  -- el historial los enseña (filtrando por «Sin registrar»)
  r := public.rd_accion(c, 'historial', jsonb_build_object('pin', '1234', 'persona', 'Sin registrar', 'limite', 50));
  assert (r->>'ok')::boolean and jsonb_array_length(r->'filas') >= 6, 'el historial recoge sus movimientos';


  -- ═══ 011: la persona que NO se ha registrado (la identifica el jefe) ═══
  -- campos nuevos en el contrato
  r := public.rd_accion(c, 'sin_registro', jsonb_build_object('pin', '1234', 'dias', 30));
  assert r ? 'identificados' and r ? 'sin_identificar' and r ? 'por_persona', 'el listado trae los campos de 011';
  assert (r->>'identificados')::int = 0 and (r->>'sin_identificar')::int = 6 and r->'por_persona' = '[]'::jsonb, 'los 6 casos de antes están sin identificar';
  assert (r->'casos'->0) ? 'usuario', 'cada caso lleva `usuario`';

  -- validaciones de `usuario`
  select id into d1 from registro.dispositivos where nombre = '#1 Carretilla';        -- tiene «Sin registrar» (caso abierto)
  select id into d2 from registro.dispositivos where nombre = '#2 Apilador';
  select id into d3 from registro.dispositivos where nombre = 'Móvil 3';
  select id into d4 from registro.dispositivos where nombre = 'Móvil 4';
  select id into d5 from registro.dispositivos where nombre = 'Móvil 5';
  perform public.rd_accion(c, 'cambiar_estado', jsonb_build_object('dispositivo_id', d2, 'persona', 'Ana', 'estado', 'operativo'));
  perform public.rd_accion(c, 'aviso_sin_registro', jsonb_build_object('pin', '1234', 'modo', 'reclamar'));       -- deja la cola de avisos vacía
  select count(*) into n from registro.usos_sin_registro;
  r := public.rd_accion(c, 'uso_sin_registro', jsonb_build_object('dispositivo_id', d2, 'persona', 'Ana', 'usuario', 'Fulano', 'tiene', ''));
  assert (r->>'ok')::boolean is false and r->>'error' like 'Elige quién lo está usando%', 'la persona tiene que estar en la lista';
  r := public.rd_accion(c, 'uso_sin_registro', jsonb_build_object('dispositivo_id', d2, 'persona', 'Nadie', 'usuario', 'Beto', 'tiene', ''));
  assert (r->>'ok')::boolean is false and r->>'error' like 'Elige quién eres%', 'quien lo anota también';
  r := public.rd_accion(c, 'uso_sin_registro', jsonb_build_object('dispositivo_id', d2, 'persona', 'Ana', 'usuario', 'Sin registrar', 'tiene', ''));
  assert (r->>'ok')::boolean is false, '«Sin registrar» no es una persona';
  assert (select count(*) from registro.usos_sin_registro) = n and (select tiene from registro.dispositivos where id = d2) is null, 'sin efectos si se rechaza';
  update registro.personas set activo = false where nombre = 'Carla';
  r := public.rd_accion(c, 'uso_sin_registro', jsonb_build_object('dispositivo_id', d2, 'persona', 'Ana', 'usuario', 'Carla', 'tiene', ''));
  assert (r->>'ok')::boolean is false, 'una persona archivada no vale';
  update registro.personas set activo = true where nombre = 'Carla';

  -- libre → lo coge la persona; caso cerrado como «identificado», pendiente de avisar
  r := public.rd_accion(c, 'uso_sin_registro', jsonb_build_object('dispositivo_id', d2, 'persona', 'ana', 'usuario', '  beto ', 'tiene', '', 'cree', 'se ignora', 'nota', 'Sin PDA'));
  assert (r->>'ok')::boolean, 'identificado sobre libre: ' || coalesce(r->>'error', '');
  select * into x from registro.usos_sin_registro where dispositivo_id = d2 order by id desc limit 1;
  assert x.por = 'Ana' and x.usuario = 'Beto' and x.cree is null and x.nota = 'Sin PDA' and x.antes is null, 'caso con quién lo anota y quién lo usa (nombres canónicos)';
  assert x.cerrado_ts = x.ts and x.cierre = 'identificado' and x.cierre_a = 'Beto' and x.cierre_por = 'Ana' and x.avisado_ts is null, 'cerrado como identificado y pendiente de avisar';
  assert (select tiene from registro.dispositivos where id = d2) = 'Beto' and (select desde from registro.dispositivos where id = d2) = x.ts, 'queda a nombre de Beto desde la hora del caso';
  assert (select persona || '|' || accion || '|' || por || '|' || nota from registro.movimientos where dispositivo_id = d2 order by id desc limit 1)
         = 'Beto|coger|Ana|Lo usaba sin registrarse · Sin PDA', 'el historial dice que lo usaba sin registrarse y quién lo anotó';
  assert not exists (select 1 from registro.usos_sin_registro where dispositivo_id = d2 and cerrado_ts is null), 'ningún caso abierto';
  assert jsonb_array_length(r->'sin_registro') = 1, 'estado: solo siguen abiertos los sin identificar (#1)';
  assert (r->>'sin_registro_pend')::int = 1, 'estado: 1 pendiente (el nuevo)';

  -- repetir sobre la misma persona: no hay nada que registrar
  r := public.rd_accion(c, 'uso_sin_registro', jsonb_build_object('dispositivo_id', d2, 'persona', 'Ana', 'usuario', 'Beto', 'tiene', 'Beto'));
  assert (r->>'ok')::boolean is false and r->>'error' like 'Beto ya figura con%', 'si ya figura a su nombre, no hay nada que registrar';
  -- pantalla desfasada con usuario
  r := public.rd_accion(c, 'uso_sin_registro', jsonb_build_object('dispositivo_id', d2, 'persona', 'Ana', 'usuario', 'Carla', 'tiene', ''));
  assert r->>'codigo' = 'cambio' and r->>'error' like 'Ahora lo tiene Beto%', 'desfase: ya lo tiene Beto';

  -- cogido por otra persona → ella lo deja (traspaso automático) y lo coge la identificada
  r := public.rd_accion(c, 'uso_sin_registro', jsonb_build_object('dispositivo_id', d2, 'persona', 'Ana', 'usuario', 'Carla', 'tiene', 'Beto'));
  assert (r->>'ok')::boolean, 'identificado sobre cogido: ' || coalesce(r->>'error', '');
  select * into x from registro.usos_sin_registro where dispositivo_id = d2 order by id desc limit 1;
  assert x.usuario = 'Carla' and x.antes = 'Beto' and x.cierre = 'identificado' and x.cierre_a = 'Carla', 'el caso recuerda quién lo tenía';
  assert (select count(*) from registro.movimientos where dispositivo_id = d2 and accion = 'dejar' and persona = 'Beto' and automatico and nota = 'Pasa a Carla' and por = 'Ana') = 1, 'Beto lo deja (traspaso a Carla)';
  assert (select tiene from registro.dispositivos where id = d2) = 'Carla', 'lo tiene Carla';

  -- un dispositivo que tiene «Sin registrar» (caso abierto) no se identifica por aquí: se asigna con Pasar (cierra el caso)
  r := public.rd_accion(c, 'uso_sin_registro', jsonb_build_object('dispositivo_id', d1, 'persona', 'Ana', 'usuario', 'Carla', 'tiene', 'Sin registrar'));
  assert (r->>'ok')::boolean and (r->>'ya')::boolean and (select tiene from registro.dispositivos where id = d1) = 'Sin registrar', 'sigue siendo «Sin registrar»';
  r := public.rd_accion(c, 'pasar', jsonb_build_object('dispositivo_id', d1, 'persona', 'Ana', 'para', 'Carla', 'de', 'Sin registrar'));
  assert (r->>'ok')::boolean and (select cierre from registro.usos_sin_registro where dispositivo_id = d1 and cerrado_ts is not null order by id desc limit 1) in ('asignado', 'devuelto'), 'Pasar cierra el caso abierto';

  -- sin `usuario` («No sé quién es») sigue igual que en 010
  perform public.rd_accion(c, 'importar_dispositivos', jsonb_build_object('pin', '1234', 'lineas', jsonb_build_array(jsonb_build_object('nombre', 'Móvil 6', 'grupo', 'móvil'), jsonb_build_object('nombre', 'Móvil 7', 'grupo', 'móvil'))));
  select id into d6 from registro.dispositivos where nombre = 'Móvil 6';
  select id into d7 from registro.dispositivos where nombre = 'Móvil 7';
  r := public.rd_accion(c, 'uso_sin_registro', jsonb_build_object('dispositivo_id', d6, 'persona', 'Ana', 'tiene', '', 'cree', 'Una chica nueva'));
  select * into x from registro.usos_sin_registro where dispositivo_id = d6 and cerrado_ts is null;
  assert (r->>'ok')::boolean and x.usuario is null and x.cree = 'Una chica nueva' and (select tiene from registro.dispositivos where id = d6) = 'Sin registrar', 'sin identificar: queda «Sin registrar» y abierto';
  perform public.rd_accion(c, 'dejar', jsonb_build_object('dispositivo_id', d6, 'persona', 'Ana', 'tiene', 'Sin registrar'));

  -- a Beto le pasa otra vez (otro dispositivo): se cuenta por persona
  r := public.rd_accion(c, 'uso_sin_registro', jsonb_build_object('dispositivo_id', d7, 'persona', 'Ana', 'usuario', 'BETO', 'tiene', ''));
  assert (r->>'ok')::boolean, 'segundo caso de Beto: ' || coalesce(r->>'error', '');
  update registro.usos_sin_registro set avisado_ts = clock_timestamp() where avisado_ts is null;
  update registro.usos_sin_registro set avisado_ts = null where id in (select id from registro.usos_sin_registro where usuario is not null);
  r := public.rd_accion(c, 'aviso_sin_registro', jsonb_build_object('pin', '1234', 'modo', 'reclamar'));
  assert jsonb_array_length(r->'casos') = 3, 'reclama los tres identificados';
  assert (r->'casos'->0) ?& array['usuario', 'por', 'cierre', 'cierre_a', 'veces_persona_30d'], 'el aviso trae la persona y cuántas veces';
  assert (select max((e->>'veces_persona_30d')::int) from jsonb_array_elements(r->'casos') e where e->>'usuario' = 'Beto') = 2, 'Beto: 2 veces en 30 días (sin distinguir mayúsculas)';
  assert (select (e->>'veces_persona_30d')::int from jsonb_array_elements(r->'casos') e where e->>'usuario' = 'Carla') = 1, 'Carla: 1 vez';
  -- un caso sin identificar no lleva «veces_persona_30d»
  update registro.usos_sin_registro set avisado_ts = null where id = (select max(id) from registro.usos_sin_registro where usuario is null);
  r := public.rd_accion(c, 'aviso_sin_registro', jsonb_build_object('pin', '1234', 'modo', 'reclamar'));
  assert jsonb_array_length(r->'casos') = 1 and (r->'casos'->0->>'usuario') is null and (r->'casos'->0->'veces_persona_30d') = 'null'::jsonb, 'sin identificar: sin cuenta por persona';

  -- estadísticas: ranking por persona y recuentos (Carla lo deja: su uso cuenta como el de cualquiera)
  perform public.rd_accion(c, 'dejar', jsonb_build_object('dispositivo_id', d2, 'persona', 'Carla', 'tiene', 'Carla'));
  r := public.rd_accion(c, 'estadisticas', jsonb_build_object('pin', '1234', 'dias', 30));
  assert (r->'sin_registro'->>'identificados')::int = 3 and (r->'sin_registro'->>'sin_identificar')::int = (r->'sin_registro'->>'total')::int - 3, 'recuentos de identificados y sin identificar';
  assert r->'sin_registro'->'por_persona'->0->>'persona' = 'Beto' and (r->'sin_registro'->'por_persona'->0->>'veces')::int = 2, 'ranking por persona: Beto 2';
  assert r->'sin_registro'->'por_persona'->1->>'persona' = 'Carla', 'luego Carla';
  assert (select count(*) from jsonb_array_elements(r->'sin_registro'->'casos') e where e->>'cierre' = 'identificado') = 3, 'casos identificados en el listado';
  assert not exists (select 1 from jsonb_array_elements(r->'personas') p where p->>'persona' = 'Sin registrar'), 'la persona identificada sí cuenta como uso normal; «Sin registrar» no';
  assert exists (select 1 from jsonb_array_elements(r->'personas') p where p->>'persona' = 'Carla'), 'Carla cuenta como persona normal';

  -- cierre 'identificado' admitido por la restricción, y uno no válido, no
  begin
    insert into registro.usos_sin_registro (dispositivo_id, dispositivo, por, cerrado_ts, cierre) values (d3, 'x', 'Ana', now(), 'inventado');
    assert false, 'un cierre inventado debería rechazarse';
  exception when check_violation then null; end;

  -- ── permisos: nada público ──
  assert not has_function_privilege('anon', 'public.rd_accion(text,text,jsonb)', 'execute'), 'anon no ejecuta rd_accion';
  assert not has_function_privilege('authenticated', 'public.rd_accion(text,text,jsonb)', 'execute'), 'authenticated no ejecuta rd_accion';
  assert has_function_privilege('service_role', 'public.rd_accion(text,text,jsonb)', 'execute'), 'service_role sí';
  assert not has_table_privilege('anon', 'registro.usos_sin_registro', 'select'), 'anon no lee los casos';
  assert not has_table_privilege('authenticated', 'registro.usos_sin_registro', 'select'), 'authenticated no lee los casos';
  assert not has_function_privilege('anon', 'registro.a_uso_sin_registro(jsonb)', 'execute'), 'anon no ejecuta la función interna';
  assert (select relrowsecurity from pg_class where oid = 'registro.usos_sin_registro'::regclass), 'RLS activada';

  raise notice 'TODO OK (010 + 011)';
end $t$;
