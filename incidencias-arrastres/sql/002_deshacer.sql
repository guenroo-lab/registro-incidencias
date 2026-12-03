-- Deshace 001_incidencias_arrastres.sql: quita la puerta y el esquema «incarr».
-- OJO: borra también todas las incidencias guardadas por la web (la hoja original no se toca).
drop function if exists public.ia_accion(text, text, jsonb);
drop schema if exists incarr cascade;
