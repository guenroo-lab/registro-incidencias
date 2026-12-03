\set ON_ERROR_STOP on
-- Pruebas de la base de datos: ejecutar en un Postgres LOCAL vacío (nunca en producción), desde esta carpeta:
--   psql -h <socket> -U postgres -d <base_vacia> -v ON_ERROR_STOP=1 -f sql_pruebas.sql
-- Crea los roles anon/authenticated/service_role y el esquema extensions como en Supabase, aplica la migración
-- dos veces (debe ser re-ejecutable) y comprueba cada acción, la clave, el bloqueo, la copia a la hoja y los permisos.
do $r$ begin
  begin create role anon nologin; exception when duplicate_object then null; end;
  begin create role authenticated nologin; exception when duplicate_object then null; end;
  begin create role service_role nologin bypassrls; exception when duplicate_object then null; end;
end $r$;
create schema if not exists extensions;
\i ../sql/001_incidencias_arrastres.sql
\i ../sql/001_incidencias_arrastres.sql
grant usage on schema extensions to service_role;

update incarr.config set clave_hash = extensions.crypt('clave-de-prueba-123', extensions.gen_salt('bf', 10)) where id = 1;

do $t$
declare r jsonb; k text := 'clave-de-prueba-123'; v_id bigint; v_id2 bigint; v_act text; v_cnt int;
begin
  -- clave
  r := public.ia_accion('mala', 'estado'); assert r->>'codigo' = 'clave', 'clave mala: ' || r::text;
  r := public.ia_accion(null, 'estado');   assert r->>'codigo' = 'clave', 'clave nula';
  r := public.ia_accion(k, 'comprobar'); assert (r->>'ok')::boolean, 'comprobar ok';
  r := public.ia_accion(k, 'nada'); assert r->>'codigo' = 'accion', 'accion desconocida';

  -- estado
  r := public.ia_accion(k, 'estado');
  assert (r->>'ok')::boolean and jsonb_array_length(r->'jefes') = 4 and r->'jefes'->>0 = 'Fran', 'estado jefes: ' || r::text;
  assert jsonb_array_length(r->'tipos') = 3 and (r->>'siguiente')::int = 14, 'estado tipos/siguiente: ' || r::text;

  -- crear: valores por defecto según el tipo
  r := public.ia_accion(k, 'crear', '{"jefe":"fran","tipo":"faltante","tienda":"malaga","plataforma":"Valencia","pedidos":["64198305"],"flete":"2000041","sscc":["2450"],"fotos":"https://drive.google.com/drive/folders/abc","comentario":" prueba "}');
  assert (r->>'ok')::boolean, 'crear: ' || r::text;
  assert r#>>'{incidencia,codigo}' = 'INC-0014' and r#>>'{incidencia,jefe}' = 'Fran' and r#>>'{incidencia,tienda}' = 'Málaga', 'crear datos: ' || r::text;
  assert (r#>>'{incidencia,expedir}')::boolean is true and r#>>'{incidencia,estado}' = 'enlaza' and r#>>'{incidencia,comentario}' = 'prueba', 'crear defecto faltante: ' || r::text;
  v_id := (r#>>'{incidencia,id}')::bigint;
  r := public.ia_accion(k, 'crear', '{"jefe":"Dani.S","tipo":"sobrante","tienda":"Mijas","plataforma":"Torija","pedidos":"87912340 87912341"}');
  assert (r->>'ok')::boolean and (r#>>'{incidencia,expedir}')::boolean is false and jsonb_array_length(r#>'{incidencia,pedidos}') = 2, 'crear sobrante: ' || r::text;
  assert r#>>'{incidencia,codigo}' = 'INC-0015', 'segundo codigo';
  v_id2 := (r#>>'{incidencia,id}')::bigint;

  -- crear: validaciones
  r := public.ia_accion(k, 'crear', '{"jefe":"Nadie","tipo":"faltante","tienda":"Mijas","plataforma":"Torija","pedidos":["12345678"]}'); assert r->>'error' = 'Elige quién eres.', 'jefe: ' || r::text;
  r := public.ia_accion(k, 'crear', '{"jefe":"Fran","tipo":"x","tienda":"Mijas","plataforma":"Torija","pedidos":["12345678"]}'); assert r->>'error' = 'Elige el tipo de incidencia.', 'tipo: ' || r::text;
  r := public.ia_accion(k, 'crear', '{"jefe":"Fran","tipo":"faltante","tienda":"Granada","plataforma":"Torija","pedidos":["12345678"]}'); assert r->>'error' = 'Elige la tienda.', 'tienda: ' || r::text;
  r := public.ia_accion(k, 'crear', '{"jefe":"Fran","tipo":"faltante","tienda":"Mijas","plataforma":"Roma","pedidos":["12345678"]}'); assert r->>'error' = 'Elige la plataforma.', 'plat: ' || r::text;
  r := public.ia_accion(k, 'crear', '{"jefe":"Fran","tipo":"faltante","tienda":"Mijas","plataforma":"Torija","pedidos":[]}'); assert r->>'error' = 'Falta el pedido.', 'pedido: ' || r::text;
  r := public.ia_accion(k, 'crear', '{"jefe":"Fran","tipo":"faltante","tienda":"Mijas","plataforma":"Torija","pedidos":["12 34"]}'); assert (r->>'ok')::boolean is false, 'pedido con espacio interno es una lista de dos y el 12 es corto: ' || r::text;
  r := public.ia_accion(k, 'crear', '{"jefe":"Fran","tipo":"faltante","tienda":"Mijas","plataforma":"Torija","pedidos":["12345678"],"flete":"abc"}'); assert r->>'error' = 'El flete son solo números.', 'flete: ' || r::text;
  r := public.ia_accion(k, 'crear', '{"jefe":"Fran","tipo":"faltante","tienda":"Mijas","plataforma":"Torija","pedidos":["12345678"],"fotos":"http://x.es"}'); assert r->>'error' = 'El enlace de las fotos no es válido.', 'fotos: ' || r::text;
  r := public.ia_accion(k, 'crear', '{"jefe":"Fran","tipo":"faltante","tienda":"Mijas","plataforma":"Torija","pedidos":["12345678;drop"]}'); assert (r->>'ok')::boolean is false, 'pedido raro';
  select count(*) into v_cnt from incarr.incidencias; assert v_cnt = 2, 'las rechazadas no guardan nada: ' || v_cnt;

  -- pasos
  r := public.ia_accion(k, 'registrar_inc', jsonb_build_object('id', v_id, 'jefe', 'Fran', 'n_inc', 'inc0000269'));
  assert (r->>'ok')::boolean and r#>>'{incidencia,n_inc}' = 'INC0000269' and (r#>>'{incidencia,inc_registrada}')::boolean and r#>>'{incidencia,estado}' = 'exp', 'registrar: ' || r::text;
  r := public.ia_accion(k, 'registrar_inc', jsonb_build_object('id', v_id, 'jefe', 'Fran', 'n_inc', 'x;y')); assert r->>'error' = 'El Nº INC no es válido.', 'n_inc raro';
  r := public.ia_accion(k, 'flete_fict', jsonb_build_object('id', v_id, 'jefe', 'Fran', 'valor', 'abc')); assert r->>'error' like 'El flete ficticio son solo números%', 'fict malo: ' || r::text;
  r := public.ia_accion(k, 'flete_fict', jsonb_build_object('id', v_id, 'jefe', 'Fran', 'valor', '97567 - 97576')); assert (r->>'ok')::boolean, 'varios fletes ficticios: ' || r::text;
  r := public.ia_accion(k, 'flete_fict', jsonb_build_object('id', v_id, 'jefe', 'Fran', 'valor', '97981'));
  assert r#>>'{incidencia,flete_fict}' = '97981' and r#>>'{incidencia,estado}' = 'correo', 'fict: ' || r::text;
  r := public.ia_accion(k, 'correo', jsonb_build_object('id', v_id, 'jefe', 'Fran'));
  assert r#>>'{incidencia,estado}' = 'ok' and r#>>'{incidencia,fecha_correo}' is not null, 'correo/cerrada: ' || r::text;
  r := public.ia_accion(k, 'deshacer_paso', jsonb_build_object('id', v_id, 'jefe', 'Fran', 'paso', 'correo'));
  assert r#>>'{incidencia,estado}' = 'correo' and r#>>'{incidencia,fecha_correo}' is null, 'deshacer correo: ' || r::text;
  r := public.ia_accion(k, 'flete_fict', jsonb_build_object('id', v_id, 'jefe', 'Fran', 'valor', 'no deja expedir'));
  assert r#>>'{incidencia,flete_fict}' = 'NO DEJA EXPEDIR' and (r#>>'{incidencia,expedir}')::boolean, 'no deja expedir: ' || r::text;
  r := public.ia_accion(k, 'expedir', jsonb_build_object('id', v_id, 'jefe', 'Fran', 'valor', false));
  assert r#>>'{incidencia,flete_fict}' = '' and (r#>>'{incidencia,expedir}')::boolean is false and r#>>'{incidencia,estado}' = 'correo', 'expedir no: ' || r::text;
  r := public.ia_accion(k, 'expedir', jsonb_build_object('id', v_id, 'jefe', 'Fran', 'valor', 'si')); assert r->>'error' = 'Elige sí o no.', 'expedir malo';
  r := public.ia_accion(k, 'deshacer_paso', jsonb_build_object('id', v_id, 'jefe', 'Fran', 'paso', 'inc'));
  assert r#>>'{incidencia,estado}' = 'enlaza' and r#>>'{incidencia,n_inc}' = '', 'deshacer inc: ' || r::text;
  r := public.ia_accion(k, 'deshacer_paso', jsonb_build_object('id', v_id, 'jefe', 'Fran', 'paso', 'nada')); assert r->>'error' = 'Paso desconocido.', 'paso desconocido';
  r := public.ia_accion(k, 'registrar_inc', jsonb_build_object('id', 999999, 'jefe', 'Fran')); assert r->>'error' = 'No existe esa incidencia.', 'no existe';

  -- editar
  r := public.ia_accion(k, 'editar', jsonb_build_object('id', v_id, 'jefe', 'Sebas', 'comentario', 'SSCC 2450 · retenido', 'pedidos', jsonb_build_array('64198305', '64198306'), 'tienda', 'Marbella'));
  assert (r->>'ok')::boolean and r#>>'{incidencia,tienda}' = 'Marbella' and jsonb_array_length(r#>'{incidencia,pedidos}') = 2 and r#>>'{incidencia,comentario}' = 'SSCC 2450 · retenido', 'editar: ' || r::text;
  r := public.ia_accion(k, 'editar', jsonb_build_object('id', v_id, 'jefe', 'Sebas')); assert r->>'error' = 'No hay nada que cambiar.', 'editar vacío';
  r := public.ia_accion(k, 'editar', jsonb_build_object('id', v_id, 'jefe', 'Sebas', 'pedidos', '[]'::jsonb)); assert r->>'error' = 'Falta el pedido.', 'editar sin pedido';

  -- listar / detalle
  r := public.ia_accion(k, 'listar', '{"dias":30}');
  assert (r->>'total')::int = 2 and jsonb_array_length(r->'incidencias') = 2 and r->'incidencias'->0->>'codigo' = 'INC-0015', 'listar orden: ' || r::text;
  r := public.ia_accion(k, 'detalle', jsonb_build_object('id', v_id));
  assert jsonb_array_length(r->'historial') >= 8 and r#>>'{historial,0,accion}' = 'Creada', 'detalle historial: ' || r::text;

  -- copia a la hoja: pendiente → confirmar con la versión → hecho; si cambia mientras tanto, sigue pendiente
  r := public.ia_accion(k, 'pendientes_espejo');
  assert jsonb_array_length(r->'filas') = 2, 'pendientes: ' || r::text;
  assert (r#>>'{filas,0,ruta}') is not null, 'trae la ruta';
  v_act := (select f->>'actualizada' from jsonb_array_elements(r->'filas') f where (f->>'id')::bigint = v_id);
  r := public.ia_accion(k, 'confirmar_espejo', jsonb_build_object('filas', jsonb_build_array(jsonb_build_object('id', v_id, 'actualizada', v_act))));
  assert (r->>'confirmadas')::int = 1, 'confirmar: ' || r::text;
  assert (select espejo from incarr.incidencias where id = v_id) = 'hecho', 'quedó hecho';
  r := public.ia_accion(k, 'comprobar');
  perform public.ia_accion(k, 'correo', jsonb_build_object('id', v_id, 'jefe', 'Fran'));
  assert (select espejo from incarr.incidencias where id = v_id) = 'pendiente', 'un cambio la vuelve a dejar pendiente';
  r := public.ia_accion(k, 'confirmar_espejo', jsonb_build_object('filas', jsonb_build_array(jsonb_build_object('id', v_id, 'actualizada', v_act))));
  assert (r->>'confirmadas')::int = 0, 'confirmar con versión vieja no cuenta: ' || r::text;
  assert (select espejo from incarr.incidencias where id = v_id) = 'pendiente', 'sigue pendiente';

  -- importar la hoja
  r := public.ia_accion(k, 'importar_hoja', $j${"filas":[
    {"codigo":"INC-0604","fecha":"26/11/2026","jefe":"Dani.A","tienda":"Mijas","tipo":"Soporte faltante","plataforma":"Valencia","procedimiento":"Enlaza2 -> Reclamaciones/Información -> Soporte documentado no conforme","pedido":"10000042","flete":"2000805","fotos":"https://drive.google.com/drive/folders/ejemplo3","comentario":"SSCC 000000000000000042","inc_registrada":true,"n_inc":"INC0000072","expedir":"Si","flete_fict":"97899","fecha_correo":"26/11/2026"},
    {"codigo":"INC-0582","fecha":"6/11/2026","jefe":"Sebas","tienda":"Mijas","tipo":"Soporte faltante","plataforma":"Valencia","procedimiento":"Enlaza2 -> Reclamaciones/Información -> Soporte documentado no c...","pedido":"10000611 - 10000923","flete":"2000795","inc_registrada":true,"n_inc":"INC0000719","expedir":"Si","flete_fict":"97567-97576","fecha_correo":"6/11/2026"},
    {"codigo":"INC-0002","fecha":"30/11/2026","jefe":"Fran","tienda":"Otros","tipo":"Mercancía cruzada","plataforma":"Otros","procedimiento":"Enlaza2 -> Reclamaciones/Información -> Mercancía cruzada. (Foto...","pedido":"10000043","flete":"1","comentario":"Es de otra tienda","inc_registrada":true,"n_inc":"ENVIADO CORREO A TIENDA","expedir":"No"},
    {"codigo":"INC-0576","fecha":"30/10/2026","jefe":"Sebas","tienda":"Mijas","tipo":"Soporte faltante","plataforma":"Torija","pedido":"10000717","flete":"2000412","inc_registrada":true,"n_inc":"INC0000255","expedir":"Si","flete_fict":"NO DEJA EXPEDIR","fecha_correo":"30/10/2026"},
    {"codigo":"INC-0604","fecha":"26/11/2026","jefe":"Dani.A","tienda":"Mijas","tipo":"Soporte faltante","plataforma":"Valencia","pedido":"10000042"},
    {"codigo":"","fecha":"26/11/2026","tipo":"Soporte faltante","pedido":"10000042"},
    {"codigo":"INC-9999","fecha":"no es fecha","tipo":"Soporte faltante","pedido":"10000042"},
    {"codigo":"INC-9998","fecha":"1/11/2026","tipo":"Cosa rara","pedido":"10000042"}]}$j$);
  assert (r->>'nuevas')::int = 4 and (r->>'repetidas')::int = 1 and (r->>'descartadas')::int = 3, 'importar: ' || r::text;
  assert (select flete from incarr.incidencias where codigo = 'INC-0002') = '', 'flete 1 = sin flete';
  assert (select array_length(pedidos, 1) from incarr.incidencias where codigo = 'INC-0582') = 2, 'dos pedidos';
  assert (select estado from (select incarr.estado_de(i) as estado from incarr.incidencias i where codigo = 'INC-0604') x) = 'ok', 'importada cerrada';
  assert (select espejo from incarr.incidencias where codigo = 'INC-0604') = 'hecho' and (select origen from incarr.incidencias where codigo = 'INC-0604') = 'hoja', 'importadas ya están en la hoja';
  assert (select n from incarr.incidencias where codigo = 'INC-0604') is null, 'sin numeración web';
  assert (select ruta from incarr.tipos where clave = 'faltante') = 'Enlaza2 -> Reclamaciones/Información -> Soporte documentado no conforme', 'ruta completa sí, recortada no';
  assert (select ruta from incarr.tipos where clave = 'cruzada') = '', 'ruta recortada no se guarda';
  assert (select hay_que_expedir from incarr.incidencias where codigo = 'INC-0002') is false and (select flete_fict from incarr.incidencias where codigo = 'INC-0576') = 'NO DEJA EXPEDIR', 'expedir y no deja';
  assert (select flete_fict from incarr.incidencias where codigo = 'INC-0582') = '97567-97576', 'varios fletes ficticios se conservan';
  assert (select estado from (select incarr.estado_de(i) as estado from incarr.incidencias i where codigo = 'INC-0582') x) = 'ok', 'varios fletes ficticios: cerrada';
  r := public.ia_accion(k, 'importar_hoja', '{"filas":[{"codigo":"INC-0604","fecha":"26/11/2026","jefe":"Dani.A","tienda":"Mijas","tipo":"Soporte faltante","plataforma":"Valencia","pedido":"10000042"}]}');
  assert (r->>'nuevas')::int = 0 and (r->>'repetidas')::int = 1, 'importar es idempotente: ' || r::text;
  r := public.ia_accion(k, 'estado'); assert (r->>'siguiente')::int = 16, 'siguiente no cuenta las importadas: ' || r::text;
  assert (r#>>'{espejo,pendientes}')::int >= 1 and r#>>'{espejo,pendiente_desde}' is not null, 'estado informa de lo pendiente de copiar: ' || (r->'espejo')::text;
  r := public.ia_accion(k, 'importar_hoja', '{"filas":[{"codigo":"INC-0013","fecha":"3/12/2026","jefe":"Fran","tienda":"Málaga","tipo":"Soporte faltante","plataforma":"Valencia","pedido":"10000463","flete":"2000041","inc_registrada":false,"expedir":""}]}');
  assert (r->>'nuevas')::int = 1, 'importar con expedir en blanco';
  assert (select hay_que_expedir from incarr.incidencias where codigo = 'INC-0013') is null, 'expedir en blanco = sin decidir (null)';
  assert (select estado from (select incarr.estado_de(i) as estado from incarr.incidencias i where codigo = 'INC-0013') x) = 'enlaza', 'sin registrar = enlaza';
  delete from incarr.incidencias where codigo = 'INC-0013';
  r := public.ia_accion(k, 'estado');

  -- una importada se puede seguir en la web y entonces sí se copia
  select id into v_id2 from incarr.incidencias where codigo = 'INC-0582';
  perform public.ia_accion(k, 'editar', jsonb_build_object('id', v_id2, 'jefe', 'Fran', 'comentario', 'revisado'));
  assert (select espejo from incarr.incidencias where id = v_id2) = 'pendiente', 'editar una importada la deja pendiente';

  -- guardar tipo y resumen
  r := public.ia_accion(k, 'guardar_tipo', '{"clave":"cruzada","ruta":"Enlaza2 -> Reclamaciones/Información -> Mercancía cruzada","expedir":false}'); assert (r->>'ok')::boolean, 'guardar tipo';
  r := public.ia_accion(k, 'guardar_tipo', '{"clave":"otra","ruta":"x"}'); assert r->>'error' = 'Tipo no válido.', 'guardar tipo malo';
  r := public.ia_accion(k, 'resumen', '{"dias":90}');
  assert (r->>'ok')::boolean and (r->>'total')::int = 6 and jsonb_array_length(r->'semanas') = 8, 'resumen: ' || r::text;
  assert (r#>>'{por_tipo,Soporte faltante}')::int = 4 and (r#>>'{por_jefe,Fran}')::int = 2, 'resumen por tipo/jefe: ' || r::text;

  -- cambiar clave
  r := public.ia_accion(k, 'cambiar_clave', '{"nueva":"corta"}'); assert r->>'error' like 'La clave nueva%', 'clave corta';
  r := public.ia_accion(k, 'cambiar_clave', '{"nueva":"otra-clave-larga-9"}'); assert (r->>'ok')::boolean, 'cambiar clave';
  r := public.ia_accion(k, 'comprobar'); assert r->>'codigo' = 'clave', 'la clave vieja ya no vale';
  r := public.ia_accion('otra-clave-larga-9', 'comprobar'); assert (r->>'ok')::boolean, 'la nueva sí';

  -- bloqueo por intentos
  for i in 1..50 loop perform public.ia_accion('mala' || i, 'comprobar'); end loop;
  r := public.ia_accion('otra-clave-larga-9', 'comprobar'); assert r->>'codigo' = 'bloqueado', 'bloqueo: ' || r::text;
  delete from incarr.fallos;
  r := public.ia_accion('otra-clave-larga-9', 'comprobar'); assert (r->>'ok')::boolean, 'desbloqueado';
end $t$;

-- permisos: anon y authenticated no pueden nada; service_role solo la puerta
set role anon;
do $t$ begin
  begin perform public.ia_accion('x', 'estado'); assert false, 'anon no debe ejecutar la puerta'; exception when insufficient_privilege then null; end;
  begin perform 1 from incarr.incidencias; assert false, 'anon no debe leer'; exception when insufficient_privilege then null; end;
end $t$;
reset role;
set role authenticated;
do $t$ begin
  begin perform public.ia_accion('x', 'estado'); assert false, 'authenticated no debe ejecutar la puerta'; exception when insufficient_privilege then null; end;
  begin perform 1 from incarr.incidencias; assert false, 'authenticated no debe leer'; exception when insufficient_privilege then null; end;
  begin perform incarr.fila(null::incarr.incidencias); assert false, 'authenticated no debe llamar a funciones internas'; exception when insufficient_privilege then null; end;
end $t$;
reset role;
set role service_role;
do $t$ declare r jsonb; begin
  r := public.ia_accion('otra-clave-larga-9', 'estado'); assert (r->>'ok')::boolean, 'service_role usa la puerta';
end $t$;
reset role;

\echo 'TODAS LAS PRUEBAS DE SQL EN VERDE'
