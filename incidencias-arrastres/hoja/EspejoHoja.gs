/**
 * Incidencias de arrastres · COPIA DE LA WEB A ESTA HOJA (pestaña INC)
 *
 * Se pega en el script de la hoja IncidenciasArrastres (Extensiones > Apps Script) como archivo nuevo «EspejoHoja».
 * Todas las funciones empiezan por ia_ para no chocar con las que ya tenga el script de la hoja.
 *
 * Qué hace
 *  - Cada 5 min pregunta a la web qué incidencias nuevas o cambiadas hay (acción «pendientes_espejo»), las escribe en
 *    la pestaña INC y se lo confirma a la web («confirmar_espejo»). Si una incidencia cambia mientras se copiaba,
 *    queda pendiente y se vuelve a copiar en la siguiente vuelta.
 *  - Una incidencia NUEVA se inserta como fila 2 (lo más reciente arriba, como ya está la hoja), con el mismo formato y las
 *    mismas casillas que la fila que había arriba. Las filas que ya existían no se tocan (solo bajan una fila).
 *  - Una incidencia que ya está en la hoja se ACTUALIZA en su fila (columnas C a O, y Q si tiene fecha de correo).
 *    La casilla «Enviar Correo» (columna P) NO se toca nunca: en la fila nueva se deja desmarcada.
 *  - La web es la que manda en las filas que ella copia: lo que se cambie a mano en esas columnas se pisa en el
 *    siguiente cambio hecho en la web. Lo que se escriba a mano en la hoja NO vuelve a la web.
 *  - Nunca borra filas ni toca otras pestañas.
 *
 * Cómo sabe qué fila es de qué incidencia: marca la fila con un «metadato de desarrollador» (invisible, se mueve con
 * la fila aunque se ordene o se inserte). Para las filas antiguas, cargadas desde la hoja, la busca por ID + fecha + pedido.
 *
 * Puesta en marcha (una vez, con la hoja abierta): ia_configurar → ia_autoprueba → ia_importarHistorico → ia_activar.
 * La clave de la web se guarda en las propiedades del script (nunca en el código).
 *
 * Permisos: si el manifiesto (appsscript.json) del script ya lista «oauthScopes», añade
 *   https://www.googleapis.com/auth/script.external_request   https://www.googleapis.com/auth/script.scriptapp
 *   https://www.googleapis.com/auth/spreadsheets              https://www.googleapis.com/auth/script.container.ui
 */

var IA = {
  HOJA: 'INC',
  URL_DEFECTO: 'https://dbxlrnupiwemnarlxmcv.supabase.co/functions/v1/incidencias-arrastres',
  PROP_URL: 'IA_URL',
  PROP_CLAVE: 'IA_CLAVE',
  META: 'ia_id',
  COLS: 17,
  CABECERA: ['ID', 'FechaHora', 'Jefe', 'Tienda', 'Tipo', 'Plataforma', 'Procedimiento', 'Pedido', 'Flete',
             'Enlace Carpeta Fotos', 'Comentario', 'INC.Registrada', 'Nº INC', 'Hay que expedir?', 'Flete Fict',
             'Enviar Correo', 'Fecha Correo'],
  TIPOS: { faltante: 'Soporte faltante', sobrante: 'Soporte sobrante', cruzada: 'Mercancía cruzada' },
  VUELTAS_MAX: 5,       // hasta 5 lotes de 40 incidencias por ejecución
  LOTE_IMPORTAR: 200
};

/* ───────────────────────── configuración ───────────────────────── */

function ia_config_() {
  var p = PropertiesService.getScriptProperties();
  var clave = p.getProperty(IA.PROP_CLAVE);
  if (!clave) throw new Error('Falta la clave de la web: ejecuta ia_configurar.');
  return { url: p.getProperty(IA.PROP_URL) || IA.URL_DEFECTO, clave: clave };
}

/** Pide la dirección de la web y la clave y las guarda en las propiedades del script. */
function ia_configurar() {
  var ui = SpreadsheetApp.getUi();
  var p = PropertiesService.getScriptProperties();
  var r1 = ui.prompt('Incidencias · dirección de la función',
    'Pulsa Aceptar para usar la de siempre, o pega otra:\n' + (p.getProperty(IA.PROP_URL) || IA.URL_DEFECTO), ui.ButtonSet.OK_CANCEL);
  if (r1.getSelectedButton() !== ui.Button.OK) return 'cancelado';
  var url = (r1.getResponseText() || '').replace(/^\s+|\s+$/g, '');
  if (url) p.setProperty(IA.PROP_URL, url);
  var r2 = ui.prompt('Incidencias · clave de la web', 'Pega la clave de acceso de la web de incidencias:', ui.ButtonSet.OK_CANCEL);
  if (r2.getSelectedButton() !== ui.Button.OK) return 'cancelado';
  var clave = (r2.getResponseText() || '').replace(/^\s+|\s+$/g, '');
  if (!clave) return 'sin clave: no se ha guardado nada';
  p.setProperty(IA.PROP_CLAVE, clave);
  return 'guardado';
}

/* ───────────────────────── llamadas a la web ───────────────────────── */

function ia_llamar_(accion, args) {
  var cfg = ia_config_();
  var resp = UrlFetchApp.fetch(cfg.url, {
    method: 'post',
    contentType: 'application/json',
    payload: JSON.stringify({ clave: cfg.clave, accion: accion, args: args || {} }),
    muteHttpExceptions: true
  });
  var cuerpo = resp.getContentText();
  var json;
  try { json = JSON.parse(cuerpo); } catch (e) { throw new Error('Respuesta no válida de la web (' + resp.getResponseCode() + ').'); }
  if (!json || json.ok !== true) throw new Error('La web rechazó «' + accion + '»: ' + ((json && json.error) || resp.getResponseCode()));
  return json;
}

/* ───────────────────────── utilidades de la hoja ───────────────────────── */

function ia_hoja_() {
  var ss = SpreadsheetApp.getActiveSpreadsheet();
  var h = ss.getSheetByName(IA.HOJA);
  if (!h) throw new Error('No existe la pestaña «' + IA.HOJA + '».');
  return h;
}
function ia_zona_() { return SpreadsheetApp.getActiveSpreadsheet().getSpreadsheetTimeZone(); }
function ia_s_(v) { return v === null || v === undefined ? '' : String(v); }
function ia_iso_(v) {
  if (v instanceof Date) return Utilities.formatDate(v, ia_zona_(), 'yyyy-MM-dd');
  var t = ia_s_(v), m;
  if ((m = t.match(/^(\d{4})-(\d{2})-(\d{2})/))) return m[1] + '-' + m[2] + '-' + m[3];
  if ((m = t.match(/^(\d{1,2})\/(\d{1,2})\/(\d{4})/))) return m[3] + '-' + ('0' + m[2]).slice(-2) + '-' + ('0' + m[1]).slice(-2);
  return '';
}
function ia_fecha_(iso) { return iso ? Utilities.parseDate(iso, ia_zona_(), 'yyyy-MM-dd') : ''; }
function ia_tokens_(v) {
  var t = ia_s_(v).split(/[^A-Za-z0-9]+/), o = [];
  for (var i = 0; i < t.length; i++) if (t[i].length >= 3) o.push(t[i]);
  return o;
}
function ia_cruzan_(a, b) {
  for (var i = 0; i < a.length; i++) for (var j = 0; j < b.length; j++) if (a[i] === b[j]) return true;
  return false;
}

/* Fila de la hoja de una incidencia de la web: 0 si no está. */
function ia_filaPorMetadato_(hoja, id) {
  var ss = hoja.getParent();
  var hallados = ss.createDeveloperMetadataFinder().withKey(IA.META).withValue(String(id)).find();
  for (var i = 0; i < hallados.length; i++) {
    var loc = hallados[i].getLocation();
    if (loc.getLocationType() !== SpreadsheetApp.DeveloperMetadataLocationType.ROW) continue;
    var rango = loc.getRow();
    if (rango && rango.getSheet().getSheetId() === hoja.getSheetId()) return rango.getRow();
  }
  return 0;
}
/* Solo para filas cargadas desde la hoja (origen «hoja»): ID + fecha, y si hay varias, que compartan algún pedido. */
function ia_filaPorDatos_(hoja, f) {
  var n = hoja.getLastRow() - 1;
  if (n < 1) return 0;
  var ab = hoja.getRange(2, 1, n, 2).getValues();
  var h = hoja.getRange(2, 8, n, 1).getValues();
  var cand = [];
  for (var i = 0; i < n; i++) {
    if (ia_s_(ab[i][0]) === f.codigo && ia_iso_(ab[i][1]) === f.fecha) cand.push(i);
  }
  if (cand.length === 1) return cand[0] + 2;
  var ped = f.pedidos || [];
  for (var k = 0; k < cand.length; k++) if (ia_cruzan_(ia_tokens_(h[cand[k]][0]), ped)) return cand[k] + 2;
  return 0;
}
function ia_marcarFila_(hoja, fila, id) {
  try { hoja.getRange(fila + ':' + fila).addDeveloperMetadata(IA.META, String(id)); }
  catch (e) { Logger.log('No se pudo marcar la fila ' + fila + ' (incidencia ' + id + '): ' + e); }
}
function ia_buscarFila_(hoja, f) {
  var fila = 0;
  try { fila = ia_filaPorMetadato_(hoja, f.id); } catch (e) { Logger.log('Búsqueda por metadato: ' + e); }
  if (!fila && f.origen === 'hoja') {
    fila = ia_filaPorDatos_(hoja, f);
    if (fila) ia_marcarFila_(hoja, fila, f.id);
  }
  return fila;
}

/* Ruta de Enlaza2 de un tipo: la de la web y, si la web aún no la tiene, la de la fila más reciente de ese tipo. */
function ia_ruta_(hoja, f, tipoNombre) {
  if (f.ruta) return f.ruta;
  var n = Math.min(hoja.getLastRow() - 1, 120);
  if (n < 1) return '';
  var v = hoja.getRange(2, 5, n, 3).getValues();       // E, F, G
  for (var i = 0; i < n; i++) if (ia_s_(v[i][0]) === tipoNombre && ia_s_(v[i][2])) return ia_s_(v[i][2]);
  return '';
}

/* Los 17 valores de la fila, en el orden de la hoja. */
function ia_valores_(hoja, f) {
  var tipo = IA.TIPOS[f.tipo] || f.tipo;
  var sscc = (f.sscc && f.sscc.length) ? 'SSCC ' + f.sscc.join(' - ') : '';
  var com = [];
  if (sscc) com.push(sscc);
  if (f.comentario) com.push(f.comentario);
  var fict = ia_s_(f.flete_fict);
  return [
    f.codigo,
    ia_fecha_(f.fecha),
    f.jefe,
    f.tienda,
    tipo,
    f.plataforma,
    ia_ruta_(hoja, f, tipo),
    (f.pedidos || []).join(' - '),
    f.flete ? Number(f.flete) : 1,                    // en la hoja, 1 = sin flete
    f.fotos || '',
    com.join('. '),
    f.inc_registrada === true,
    f.n_inc || '',
    f.expedir === true ? 'Si' : (f.expedir === false ? 'No' : ''),
    /^[0-9]+$/.test(fict) ? Number(fict) : fict,
    false,                                            // «Enviar Correo»: nunca se marca desde aquí
    f.fecha_correo ? ia_fecha_(f.fecha_correo) : ''
  ];
}

function ia_insertarArriba_(hoja) {
  hoja.insertRowBefore(2);
  if (hoja.getLastRow() >= 3) {
    var origen = hoja.getRange(3, 1, 1, IA.COLS), destino = hoja.getRange(2, 1, 1, IA.COLS);
    origen.copyTo(destino, SpreadsheetApp.CopyPasteType.PASTE_FORMAT, false);
    origen.copyTo(destino, SpreadsheetApp.CopyPasteType.PASTE_DATA_VALIDATION, false);
  }
  return 2;
}

/* Escribe una incidencia: la actualiza si ya está en la hoja, si no la inserta arriba. */
function ia_escribirFila_(hoja, f) {
  var v = ia_valores_(hoja, f);
  var fila = ia_buscarFila_(hoja, f);
  if (!fila) {
    fila = ia_insertarArriba_(hoja);
    hoja.getRange(fila, 1, 1, IA.COLS).setValues([v]);
    ia_marcarFila_(hoja, fila, f.id);
    return 'insertada';
  }
  hoja.getRange(fila, 3, 1, 13).setValues([v.slice(2, 15)]);           // C..O
  if (f.fecha_correo) hoja.getRange(fila, 17).setValue(v[16]);          // Q solo si hay fecha: no borra la que ponga el correo de la hoja
  return 'actualizada';
}

/* ───────────────────────── la copia (se ejecuta sola cada 5 min) ───────────────────────── */

function ia_copiarPendientes() {
  var lock = LockService.getScriptLock();
  if (!lock.tryLock(25000)) return { omitido: 'ya hay otra copia en marcha' };
  try {
    var hoja = ia_hoja_();
    var res = { insertadas: 0, actualizadas: 0, errores: [] };
    for (var vuelta = 0; vuelta < IA.VUELTAS_MAX; vuelta++) {
      var filas = ia_llamar_('pendientes_espejo', {}).filas || [];
      if (!filas.length) break;
      var conf = [];
      for (var i = 0; i < filas.length; i++) {
        try {
          var que = ia_escribirFila_(hoja, filas[i]);
          if (que === 'insertada') res.insertadas++; else res.actualizadas++;
          conf.push({ id: filas[i].id, actualizada: filas[i].actualizada });
        } catch (e) {
          res.errores.push(filas[i].codigo + ': ' + e);
          Logger.log('Error copiando ' + filas[i].codigo + ': ' + e);
        }
      }
      if (conf.length) ia_llamar_('confirmar_espejo', { filas: conf });
      if (conf.length < filas.length) break;                // algo falló: no insistir en esta vuelta
    }
    return res;
  } finally {
    lock.releaseLock();
  }
}

/* ───────────────────────── una sola vez ───────────────────────── */

/** Carga a la web todo lo que ya hay en la hoja. Se puede repetir sin miedo: lo ya cargado se salta. */
function ia_importarHistorico() {
  var hoja = ia_hoja_();
  var n = hoja.getLastRow() - 1;
  if (n < 1) return { nuevas: 0, repetidas: 0, descartadas: 0 };
  var datos = hoja.getRange(2, 1, n, IA.COLS).getValues();
  var visto = {}, filas = [];
  for (var i = 0; i < n; i++) {
    var r = datos[i];
    if (!ia_s_(r[0]) && !ia_s_(r[7])) continue;
    var tipo = ia_s_(r[4]), proc = '';
    if (!visto[tipo] && ia_s_(r[6])) { proc = ia_s_(r[6]); visto[tipo] = true; }     // la ruta de cada tipo, una sola vez
    filas.push({
      codigo: ia_s_(r[0]), fecha: ia_iso_(r[1]), jefe: ia_s_(r[2]), tienda: ia_s_(r[3]), tipo: tipo, plataforma: ia_s_(r[5]),
      procedimiento: proc, pedido: ia_s_(r[7]), flete: ia_s_(r[8]), fotos: ia_s_(r[9]), comentario: ia_s_(r[10]),
      inc_registrada: r[11] === true, n_inc: ia_s_(r[12]), expedir: ia_s_(r[13]), flete_fict: ia_s_(r[14]), fecha_correo: ia_iso_(r[16])
    });
  }
  var tot = { nuevas: 0, repetidas: 0, descartadas: 0 };
  for (var d = 0; d < filas.length; d += IA.LOTE_IMPORTAR) {
    var r2 = ia_llamar_('importar_hoja', { filas: filas.slice(d, d + IA.LOTE_IMPORTAR) });
    tot.nuevas += r2.nuevas; tot.repetidas += r2.repetidas; tot.descartadas += r2.descartadas;
  }
  Logger.log('Histórico: ' + JSON.stringify(tot));
  return tot;
}

/** Activa la copia automática cada 5 minutos (si ya estaba, la deja una sola vez). */
function ia_activar() {
  var ts = ScriptApp.getProjectTriggers();
  for (var i = 0; i < ts.length; i++) if (ts[i].getHandlerFunction() === 'ia_copiarPendientes') ScriptApp.deleteTrigger(ts[i]);
  ScriptApp.newTrigger('ia_copiarPendientes').timeBased().everyMinutes(5).create();
  return 'activada: cada 5 minutos';
}
/** Para la copia automática (no borra nada). */
function ia_desactivar() {
  var ts = ScriptApp.getProjectTriggers(), n = 0;
  for (var i = 0; i < ts.length; i++) if (ts[i].getHandlerFunction() === 'ia_copiarPendientes') { ScriptApp.deleteTrigger(ts[i]); n++; }
  return 'desactivada (' + n + ')';
}

/**
 * Comprueba todo sin escribir en INC: clave y conexión con la web, cabecera de la pestaña y que los metadatos
 * de fila funcionan (lo prueba en una pestaña temporal que borra al acabar). Ejecútala antes de activar nada.
 */
function ia_autoprueba() {
  var out = [];
  ia_llamar_('comprobar', {});
  out.push('✓ Conexión y clave de la web correctas');
  var hoja = ia_hoja_();
  var cab = hoja.getRange(1, 1, 1, IA.COLS).getValues()[0], mal = [];
  for (var i = 0; i < IA.COLS; i++) if (ia_s_(cab[i]) !== IA.CABECERA[i]) mal.push((i + 1) + ': «' + ia_s_(cab[i]) + '» en vez de «' + IA.CABECERA[i] + '»');
  if (mal.length) throw new Error('La cabecera de ' + IA.HOJA + ' no es la esperada → ' + mal.join(' · '));
  out.push('✓ Cabecera de ' + IA.HOJA + ' correcta (A:Q)');
  var ss = hoja.getParent(), tmp = ss.insertSheet('ia_prueba_tmp');
  try {
    tmp.getRange(2, 1).setValue('x');
    tmp.getRange('2:2').addDeveloperMetadata(IA.META, 'prueba');
    var fila = 0, hallados = ss.createDeveloperMetadataFinder().withKey(IA.META).withValue('prueba').find();
    for (var j = 0; j < hallados.length; j++) {
      var loc = hallados[j].getLocation();
      if (loc.getLocationType() === SpreadsheetApp.DeveloperMetadataLocationType.ROW) fila = loc.getRow().getRow();
    }
    if (fila !== 2) throw new Error('los metadatos de fila no funcionan (devolvió fila ' + fila + ')');
    tmp.insertRowBefore(2);
    hallados = ss.createDeveloperMetadataFinder().withKey(IA.META).withValue('prueba').find();
    if (!hallados.length || hallados[0].getLocation().getRow().getRow() !== 3) throw new Error('el metadato no se mueve con la fila');
    out.push('✓ Metadatos de fila: se crean y se mueven con la fila');
  } finally {
    ss.deleteSheet(tmp);
  }
  var t = ia_llamar_('estado', {});
  out.push('✓ La web tiene ' + (t.espejo ? t.espejo.pendientes : '?') + ' incidencia(s) pendientes de copiar');
  Logger.log(out.join('\n'));
  return out;
}
