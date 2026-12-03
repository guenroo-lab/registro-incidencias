# Incidencias de arrastres · web + copia a la hoja

Web para llevar las incidencias de arrastres (soporte faltante, soporte sobrante, mercancía cruzada) en vez de
trabajar directamente en el Sheet **IncidenciasArrastres**. Cada incidencia pasa por tres pasos:
**1)** registrar en Enlaza2 (Nº INC) → **2)** ¿hay que expedir? (flete ficticio, o «NO DEJA EXPEDIR») → **3)** correo a tienda.

Los datos viven en Supabase (proyecto HODOS, plan Free, esquema nuevo `incarr`) y cada incidencia nueva o cambiada
se **copia sola a la hoja** (pestaña `INC`, fila 2, lo más reciente arriba) con un script de la propia hoja. La hoja y su
script de correo siguen funcionando igual; nada se borra de ella.

## Piezas

| Carpeta / archivo | Qué es |
|---|---|
| `index.html`, `manifest.webmanifest`, `sw.js`, `icono*` | La web (una sola página estática, sin servidor propio; se publica en GitHub Pages como Anubis). Móvil, escritorio, claro/oscuro. |
| `supabase/incidencias-arrastres.ts` | Función de borde (sin JWT): recibe `{clave, accion, args}`, llama a `public.ia_accion` con la clave de servicio (solo vive en el entorno de la función) y devuelve el JSON. |
| `sql/001_incidencias_arrastres.sql` | Tablas, funciones y la única puerta `public.ia_accion`. Se puede ejecutar dos veces. Termina con `revoke … from public, anon, authenticated; grant execute … to service_role`: nada público. |
| `sql/002_deshacer.sql` | Quita la puerta y el esquema (borra también las incidencias guardadas por la web; la hoja no se toca). |
| `hoja/EspejoHoja.gs` | Script que se pega en la hoja: copia web → hoja cada 5 min y carga el histórico de la hoja a la web. |
| `pruebas/` | `sql_pruebas.sql` (base), `web_e2e.js` (web + base, con navegador), `espejo_hoja_test.js` (script de la hoja contra una hoja simulada). |

## Seguridad

- Sin clave no se obtiene nada: la web pide una clave de acceso (se guarda en el aparato y se quita de la barra de direcciones
  si se entra con `?k=…`). En la base va como hash bcrypt; 50 intentos fallidos en 10 min bloquean.
- La clave de servicio de Supabase no está en la web ni en el repo. Tampoco la clave de acceso: la elige Pedro al aplicar el SQL.
- El script de la hoja guarda la clave en las propiedades del script (`ia_configurar`), nunca en el código.
- Egress del plan Free: la web solo hace consultas estrechas (`listar` de 60 días como máximo 1.000 filas) y el script de la hoja
  hace una consulta casi vacía cada 5 min.

## Qué cambia frente a trabajar en la hoja

- Se apunta y se avanza en la web; la hoja se rellena sola en menos de 5 min. Las incidencias nuevas salen **arriba**, con el formato
  y las casillas de la fila de arriba. Las filas que ya había solo bajan.
- La numeración continúa la de la hoja (`INC-0014`…). Si alguien crea una fila a mano en la hoja mientras conviven, el ID puede repetirse
  (la copia no mezcla las filas: cada incidencia se localiza por una marca invisible de fila).
- Lo que se cambie **en la web** pisa las columnas C–O de **su** fila. Lo que se escriba **a mano en la hoja** no vuelve a la web.
- La casilla **Enviar Correo** (P) no se toca nunca. En la web el paso 3 es: copiar el texto o abrir el correo y marcar «Correo
  enviado» (queda la fecha en la columna Q). La web **no envía correos** por sí sola.
- `SSCC` es un campo propio en la web; en la hoja va dentro de Comentario («SSCC 2450 - 2451. …»), como se escribe hoy.
- Flete vacío = `1` en la hoja (como ya se hace). Varios pedidos o varios fletes ficticios se escriben con « - » / «-».
- Fotos: enlace de carpeta de Drive, como hoy.

## Puesta en marcha (solo con el OK de Pedro)

1. **Base:** pegar `sql/001_incidencias_arrastres.sql` en el editor SQL de Supabase (proyecto HODOS) y después fijar la clave
   (`update incarr.config set clave_hash = extensions.crypt('LA_CLAVE', extensions.gen_salt('bf', 10)) where id = 1;`).
2. **Función:** `supabase functions deploy incidencias-arrastres --no-verify-jwt` (o desplegar `supabase/incidencias-arrastres.ts`).
3. **Web:** publicar esta carpeta en GitHub Pages. Entrar una vez con `…/incidencias-arrastres/?k=LA_CLAVE`.
4. **Hoja:** pegar `hoja/EspejoHoja.gs` en el script de la hoja y ejecutar en este orden `ia_configurar` → `ia_autoprueba` →
   `ia_importarHistorico` → `ia_activar`. Si el manifiesto lista `oauthScopes`, añadir los de la cabecera del archivo.

Vuelta atrás: `ia_desactivar` (la hoja deja de recibir copias), quitar la web de Pages y, si se quiere, `sql/002_deshacer.sql`.

## Pruebas

```bash
# base (Postgres local vacío)
psql -h /tmp/pgtest -U postgres -d t1 -v ON_ERROR_STOP=1 -q -f pruebas/sql_pruebas.sql
# web + base, con navegador (guarda capturas si se pasa SHOTS)
NODE_PATH=$(npm root -g) PGSOCK=/tmp/pgtest node pruebas/web_e2e.js
# script de la hoja con una hoja simulada
NODE_PATH=$(npm root -g) PGSOCK=/tmp/pgtest node pruebas/espejo_hoja_test.js
```

**Sin probar con los datos reales:** la hoja de verdad (formatos, casillas, filtros, protecciones, si algún otro script reacciona
a las filas nuevas), la función de borde desplegada y la web publicada. Por eso `ia_autoprueba` existe: comprueba la conexión, la
cabecera de `INC` y los metadatos de fila antes de activar nada.
