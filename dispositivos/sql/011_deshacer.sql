-- ============================================================================
-- Deshacer 011 (uso sin registro con la persona): vuelve a lo de 010.
-- BORRA los casos «identificados» (los que ya quedaron a nombre de la persona; sus movimientos en el historial se conservan) y la
-- columna `usuario`. Después hay que volver a ejecutar 010_uso_sin_registro.sql, que deja las funciones como estaban.
-- ============================================================================
delete from registro.usos_sin_registro where cierre = 'identificado' or usuario is not null;
drop index if exists registro.usos_sr_usuario;
alter table registro.usos_sin_registro drop constraint if exists usos_sr_cierre_ck;
alter table registro.usos_sin_registro add constraint usos_sin_registro_cierre_check check (cierre in ('devuelto', 'asignado'));
alter table registro.usos_sin_registro drop column if exists usuario;
-- ahora: volver a ejecutar dispositivos/sql/010_uso_sin_registro.sql
