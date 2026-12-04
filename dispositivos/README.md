# Anubis · Registro de máquinas y dispositivos

Web simple (móvil y ordenador) para apuntar **quién coge cada dispositivo o máquina y cuándo lo deja**.
Pantalla de **cuadros** (verde = libre, color de acento = ocupado, ámbar = lleva cogido desde un día anterior),
botones **Coger / Dejar**, **historial** con filtros (dispositivo, persona, movimiento, fechas) y descarga en CSV,
y **Ajustes** para editar las listas de dispositivos y personas. Mismo estilo que RYU y Kairos.

Está **fuera del entorno de Leroy Merlin**: web estática en GitHub Pages + una base de datos propia en Supabase.
No hay conexión en vivo con ningún sistema de la empresa: las listas se copiaron una vez y se editan en Ajustes.

## Cómo se entra

Con un enlace que lleva la clave: `https://guenroo-lab.github.io/registro-incidencias/dispositivos/?k=<clave>`.
La web guarda la clave en ese aparato y la quita de la barra de direcciones. Sin clave solo se ve la pantalla de acceso.
La clave se cambia en **Ajustes → Otros → Cambiar la clave** (hay que pasar el enlace nuevo a los demás).

## Cómo está montado

```
navegador ──POST {clave, accion, args}──▶ función de borde «dispositivos» ──▶ public.rd_accion() ──▶ esquema «registro»
```

- `index.html`: toda la web (sin dependencias salvo la tipografía de Google Fonts). No lleva ningún secreto: solo la dirección de la función.
- `supabase/dispositivos.ts`: función de borde (sin verificación de JWT). Valida la forma de la petición y llama a `rd_accion` con la
  clave de servicio, que vive solo en el entorno de la función.
- `sql/001_registro_dispositivos.sql`: esquema `registro` (tablas con RLS y **sin permisos** para `anon`/`authenticated`) y la única
  puerta, `public.rd_accion(clave, accion, args)`, `security definer`, ejecutable solo por `service_role`. La clave se guarda con
  bcrypt; 50 intentos fallidos en 10 minutos bloquean los intentos 10 minutos. Re-ejecutable.
- `sql/003_pin_y_avisos.sql`: PIN de 4 dígitos (hash bcrypt, 10 fallos en 10 minutos bloquean 10 minutos) y avisos de avería.
  Con PIN puesto, el **servidor** lo exige para historial, exportar, avisos de los jefes, resolver avisos, ajustes y cambio de clave
  o de PIN; coger, dejar, avisar y ver el estado no lo piden. Sin PIN puesto no se exige. La migración no lleva ningún PIN.
- `sql/007_mejoras.sql` (requiere 001 y 003; re-ejecutable): fuera de servicio, traspaso directo («pasar»), estadísticas y hora real de los
  apuntes hechos sin conexión (`cuando`: hasta 2 días antes, nunca en el futuro ni antes del último movimiento; los reenvíos no
  duplican nada). `sql/007_deshacer.sql` la quita (vuelve a 001 + 003 y borra el registro de paradas).
- `sql/008_sincronizacion_centinela.sql` (requiere 001, 003 y 007; re-ejecutable): estados (operativo · con fallo · averiado · en reparación ·
  baja), la acción `cambiar_estado` (pulsación larga) y la sincronización con Centinela (`sync_centinela`, cola `cambios_estado`). Hay que
  **volver a desplegar** `supabase/dispositivos.ts` (lleva las dos acciones nuevas). `sql/008_deshacer.sql` la quita (antes hay que volver a
  ejecutar 007).
- `sql/009_estado_sin_pin_con_razon.sql` (requiere 001, 003, 007 y 008; re-ejecutable, no toca tablas): `cambiar_estado` y `fuera_servicio` **ya no
  piden el PIN** (los puede hacer cualquier persona de la lista, jefe u operario); la **razón** del estado se guarda siempre (también al volver a
  operativo), el **Historial** enseña los cambios de estado (acción `estado`, con razón, quién y estado anterior; los de Centinela salen como
  «Centinela») y `estado()` trae `estado_por`. `sync_centinela` y la zona de jefes siguen pidiendo PIN. A Centinela solo se le manda la razón si el
  estado no es operativo. `sql/009_deshacer.sql` + volver a ejecutar 008 lo deshace.
- `sql/010_uso_sin_registro.sql` (requiere 001, 003, 007, 008 y 009; re-ejecutable): la acción **`uso_sin_registro`** (pulsación larga → «Lo está usando alguien
  sin registrarse», sin PIN): deja el dispositivo cogido por el nombre reservado **«Sin registrar»** (un disparador cierra el caso solo al dejarlo, asignarlo o
  darlo de baja), guarda un caso en `registro.usos_sin_registro` (quién avisó, a quién cree, nota, quién lo tenía antes) y avisa a Pedro por Centinela. Acciones
  nuevas con PIN: `sin_registro` (casos de un periodo) y `aviso_sin_registro` (Centinela **reclama** los casos pendientes de avisar y, si el correo falla,
  los **libera**). `estado()` trae `sin_registro` y `sin_registro_pend`; `a_estadisticas` suma un bloque `sin_registro` y no cuenta «Sin registrar» como persona.
  El nombre queda reservado (ninguna persona puede llamarse así). Hay que **volver a desplegar** `supabase/dispositivos.ts` (lleva las tres acciones nuevas).
  `sql/010_deshacer.sql` la quita (después, volver a ejecutar 007, 008 y 009; **borra** los casos guardados).
- `sql/011_uso_sin_registro_persona.sql` (requiere 010; re-ejecutable; no cambia `supabase/dispositivos.ts`): lo que se anota es **la persona que usa el dispositivo sin
  haberse registrado** (la identifica el jefe de equipo, que consta como quien lo anota). `uso_sin_registro` acepta `usuario` (persona activa de la lista): el
  dispositivo queda **a su nombre** (si lo tenía otra persona, esta lo deja con «Pasa a <persona>») y el caso se guarda ya **cerrado como `identificado`**, pendiente de
  avisar a Pedro. Sin `usuario` («No sé quién es») sigue como en 010 («Sin registrar», caso abierto, `cree` opcional). Los casos llevan `usuario`; `sr_resumen` suma
  `identificados`, `sin_identificar` y el ranking `por_persona`; el aviso trae `veces_persona_30d`. `sql/011_deshacer.sql` vuelve a la 010 (borra los casos
  identificados; después, volver a ejecutar 010).
- `sql/012_nombre_desde_centinela.sql` (requiere 001, 003, 007, 008 y 009; re-ejecutable; no cambia `supabase/dispositivos.ts` ni Centinela): **el nombre de un dispositivo o
  máquina vinculado sigue a Centinela**. Antes `sync_centinela` solo usaba el nombre para dar de alta un cuadro y un renombrado en Centinela nunca llegaba a Anubis. Ahora se guarda
  en `dispositivos.origen_nombre` el último nombre que mandó Centinela y, cuando cambia, Anubis lo renombra (un nombre puesto a mano en Anubis se respeta mientras Centinela no
  cambie el suyo; si el nombre ya lo lleva otro cuadro se añade « (2)»). La respuesta suma `resumen.renombrados` y la lista `renombrados` (antes/después). Los cuadros creados a mano
  antes de la sincronización solo anotan el nombre de Centinela la primera vez. `pruebas/sql_pruebas_nombre_centinela.sql` prueba la cadena 001–012. `sql/012_deshacer.sql` vuelve
  a la función de 009 y quita la columna.
- `sql/002_deshacer.sql`: lo quita todo (**borra** también el historial).
- `pruebas/sql_pruebas.sql`, `pruebas/sql_pruebas_pin_avisos.sql`, `pruebas/sql_pruebas_mejoras.sql` y `pruebas/sql_pruebas_centinela.sql`:
  pruebas de la base de datos para un Postgres local vacío (ver la cabecera de cada archivo); `pruebas/sql_pruebas_sin_registro.sql` prueba la 010 y la 011 (cadena completa
  001, 003, 007, 008, 009, 010 y 011, estas dos últimas dos veces) y `pruebas/ui_sin_registro.js` la pantalla del uso sin registrar. `pruebas/ui_estados.js` prueba la web en
  Chromium con la función simulada (`node dispositivos/pruebas/ui_estados.js`, necesita Playwright). `pruebas/ui_menu_premium.js` prueba el menú de
  coger / dejar / pasar (elegir persona con búsqueda, grupos y recientes, nota opcional), el diseño apaisado y que la pantalla de coger ocupe todo el ancho sin cortar nombres.
  La elección de persona (`elegirPersona`, `abrirModal({ancho:true})`) abre una hoja a pantalla casi completa con fichas grandes (nombre entero, sin recortar) y el buscador junto a los filtros.
- `manifest.webmanifest`, `sw.js` e `icono-*.png`: la web se puede instalar en el móvil y abre sin cobertura (el service worker guarda
  solo la propia web y las tipografías; las llamadas al servidor nunca pasan por él). Para obligar a recargar a todos, cambiar `VERSION` en `sw.js`.
  El manifiesto lleva `"orientation": "any"` (vertical y horizontal, necesario en tablet); con `"portrait"` la app instalada se queda bloqueada en vertical.
  En horizontal (tablet, `orientation:landscape`) los controles de «Ahora» (Máquinas/Dispositivos, resumen, búsqueda, cierre) van arriba en dos filas
  y los cuadros usan todo el ancho; en vertical no cambia nada. Si una app ya instalada sigue en vertical tras publicar: quitarla del inicio y volver a instalarla.

Los datos iniciales (personas y dispositivos) y la clave **no están en este repositorio** (es público): se cargan aparte.

## Poner en marcha / mover a otro proyecto de Supabase

1. Ejecutar `sql/001_registro_dispositivos.sql`, `sql/003_pin_y_avisos.sql`, `sql/007_mejoras.sql`, `sql/008_sincronizacion_centinela.sql`, `sql/009_estado_sin_pin_con_razon.sql`, `sql/010_uso_sin_registro.sql` y `sql/011_uso_sin_registro_persona.sql` en el editor SQL del proyecto (si el editor
   corta textos largos, partirlos por funciones en trozos de unos 8.000 caracteres).
2. Cargar las personas y los dispositivos iniciales (o dejarlas vacías y usar Ajustes → Importar lista).
3. Fijar la clave inicial (guardada con hash):
   `update registro.config set clave_hash = extensions.crypt('LA-CLAVE', extensions.gen_salt('bf', 10)) where id = 1;`
   Y el PIN de los jefes (o ponerlo desde Ajustes → Otros → «Poner un PIN»):
   `update registro.config set pin_hash = extensions.crypt('1234', extensions.gen_salt('bf', 10)) where id = 1;`
4. Desplegar `supabase/dispositivos.ts` como función `dispositivos` sin verificación de JWT.
5. Si el proyecto es otro, cambiar la dirección de la función en `index.html` (constante `API`).

## Notas de uso

- «Cogerlo yo» sobre algo ocupado lo pasa de una persona a otra y deja constancia de que la primera lo deja.
- Dejar lo puede registrar otra persona (queda «lo registró X»).
- Archivar un dispositivo o una persona la quita de las listas pero conserva el historial. No se puede archivar algo en uso.
- Importar lista: una línea por dispositivo, `Nombre ; Tipo ; Serie` (tipo y serie opcionales), o columnas pegadas desde una hoja.
- **PIN de jefes:** las pestañas Avisos, Historial y Ajustes están escondidas detrás del candado «Jefes». Se bloquean solas tras
  10 minutos sin tocar nada y con el botón del candado. El PIN se cambia en Ajustes → Otros.
- **Avisos:** «Avisar de un problema» (en el cuadro de cualquier dispositivo) deja un aviso con quién y qué. Sale como insignia
  en el cuadro, en un banner de «Ahora» y al coger ese dispositivo. Los jefes los ven en Avisos y los marcan como resueltos.
- **Mensajes:** al coger una máquina sale «Revisa el agua y el estado antes de coger la máquina»; al dejar un móvil o lector,
  «Asegúrate de dejar bien conectado el dispositivo en carga».
- **Estados (008):** **pulsación larga** (0,6 s) sobre un cuadro, o «Cambiar estado» en su menú, abre las opciones de estado (**sin PIN**: cualquiera
  puede; después se elige quién eres y se escribe la razón). Máquinas: operativo · **con fallo** (se puede coger; al coger sale la nota del fallo) · **averiado** y **en reparación**
  (NO se puede coger: sale un mensaje; cuadro rayado). Dispositivos: operativo · averiado · en reparación · **baja** (desaparece de las
  listas; si alguien lo tenía se anota que lo deja; el historial se conserva; volver a operativo lo reactiva). **Razón del estado** (campo libre, 200 letras): obligatoria para
  averiado, en reparación y con fallo (mínimo 5 letras, Centinela la necesita), opcional para operativo («qué se ha hecho») y baja. Se ve en el
  cuadro y en la tarjeta, en el menú del estado (con quién y desde cuándo) y en el Historial (009). El «fuera de servicio» de antes es ahora «averiado» (los que estaban fuera
  pasaron a averiado).
- **Uso sin registrar (010 + 011):** en la pulsación larga hay una opción aparte, **«Lo está usando alguien sin registrarse»**: el **jefe de equipo** elige quién
  lo anota (lista; sale preseleccionado el último de este aparato) y **quién lo está usando sin haberse registrado**; el dispositivo queda **a nombre de esa
  persona** desde ese momento (si lo tenía otra, se anota que lo deja con «Pasa a <persona>») y Pedro recibe el aviso con su nombre. Si no sabe quién es, elige
  **«No sé quién es»** (opcionalmente «quién crees que es» y qué ha pasado): el dispositivo queda como «SIN REGISTRAR» (cuadro rayado en rojo) hasta que alguien lo
  **deja**, se **asigna a quien lo usa** («Asignarlo a quien lo usa», en su menú) o lo coge otra persona. Un aviso rojo arriba cuenta los que siguen sin identificar,
  y las estadísticas enseñan quién no se registró más veces, los dispositivos y cómo acabó cada caso. Pedro recibe un correo desde Centinela (UN correo por pasada
  con los casos nuevos, solo a él) para hablarlo con la persona implicada.
- **Sincronización con Centinela (008):** las pestañas **Dispositivos** y **Maquinaria** de Centinela son la fuente de las altas y de los
  estados, y Anubis es el puente (Supabase): Centinela manda su fotografía con `sync_centinela` y Anubis contesta con los cambios de estado
  hechos aquí que Centinela aún no ha reflejado; Centinela los aplica y los confirma en la siguiente llamada. Mientras un cambio de Anubis
  esté pendiente, lo que mande Centinela no lo pisa. Vinculación: por (origen, id) y, la primera vez, por número de serie (las máquinas
  también por su «#N»). Las máquinas nuevas de Centinela se dan de alta solas; los **dispositivos nuevos NO** hasta que el jefe de área lo
  active en Centinela (Quién tiene qué → Conexión), porque el «serie» de un móvil allí puede ser el IMEI y se duplicarían cuadros; los que no
  se vinculan salen en el resumen como «sin vincular». Anubis no toca nunca quién tiene qué. La web de Anubis se refresca sola cada minuto, así que
  un cambio de Centinela se ve en ≈ 1 min si alguien guarda o abre Centinela, o en hasta ≈ 6 min si no (activador de 5 min).
- **Fuera de servicio (007):** sigue existiendo la acción por si queda una web antigua abierta; equivale a poner «averiado».
- **Pasar a otra persona:** en un cuadro ocupado, «Pasar a otra persona» anota en un paso que quien lo tenía lo deja y que la otra
  persona lo recibe, con la misma hora.
- **Cierre de turno:** en la última media hora de cada turno (mañana 14:00, tarde 22:00) y la siguiente sale una lista de lo que
  sigue sin devolver, con «Dejar» y «Pasar» en cada fila (una vez por turno y aparato); el botón «Cierre de turno» de «Ahora» la abre
  cuando quieras. Además, Centinela manda por correo el aviso de las 8 h y la lista del cierre a los jefes (ver `AvisosRegistroDispositivos.gs`
  en el repositorio de Centinela).
- **Estadísticas (jefes):** dentro de Historial. Usos, horas, olvidos de más de 8 h, traspasos, paradas, quién y qué más se usa, lo que
  no se usa y las horas con más movimiento, a 7, 30 o 90 días.
- **Sin cobertura:** coger, dejar, pasar y avisar se guardan en el aparato y se envían solos al volver la cobertura, con la hora real.
  Cambiar el estado y lo que pide PIN no se aplazan (necesitan conexión). Si al enviarlo el servidor lo rechaza, sale un aviso con lo que no se pudo guardar.
- **Tema:** por defecto claro con el rojo Taisa; quien ya eligió otro tema lo conserva.
