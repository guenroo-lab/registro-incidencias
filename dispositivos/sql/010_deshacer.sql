-- ============================================================================
-- Deshace 010_uso_sin_registro.sql: quita el disparador, las funciones y la tabla de casos (BORRA los casos guardados).
-- Después hay que volver a ejecutar, en este orden, 007_mejoras.sql, 008_sincronizacion_centinela.sql y
-- 009_estado_sin_pin_con_razon.sql: restauran `estado()`, `a_estadisticas()` y `rd_accion()` tal y como eran antes de 010.
-- Si algún dispositivo sigue cogido por «Sin registrar», hay que dejarlo antes desde Anubis (o con:
--   update registro.dispositivos set tiene = null, desde = null where tiene = 'Sin registrar';  ).
-- Y vuelve a desplegar la versión anterior de supabase/dispositivos.ts (o dejarla: las acciones nuevas darán «Acción desconocida»).
-- ============================================================================
drop trigger if exists cerrar_sin_registro on registro.dispositivos;
drop function if exists registro.trg_cerrar_sin_registro();
drop function if exists registro.a_uso_sin_registro(jsonb);
drop function if exists registro.a_sin_registro(jsonb);
drop function if exists registro.a_aviso_sin_registro(jsonb);
drop function if exists registro.sr_resumen(timestamptz, int);
drop table if exists registro.usos_sin_registro;
alter table registro.personas drop constraint if exists personas_nombre_reservado_ck;
