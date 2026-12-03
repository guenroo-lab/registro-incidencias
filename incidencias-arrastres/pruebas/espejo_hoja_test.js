// Prueba de ../hoja/EspejoHoja.gs con una HOJA SIMULADA en memoria y la base REAL (SQL de ../sql) en un Postgres LOCAL.
// Las llamadas a la web (UrlFetchApp) ejecutan public.ia_accion en el Postgres local, como haría la función de borde.
// No toca ninguna hoja ni ninguna base de producción.
//   NODE_PATH=$(npm root -g) PGSOCK=/tmp/pgtest node espejo_hoja_test.js
process.env.TZ = 'Europe/Madrid';
const { execFileSync } = require('child_process');
const assert = require('assert');
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const SOCK = process.env.PGSOCK || '/tmp/pgtest';
const DB = 't3';
const CLAVE = 'clave-de-prueba-123';

function psql(db, sql, vars, input) {
  const args = ['-h', SOCK, '-U', 'postgres', '-d', db, '-v', 'ON_ERROR_STOP=1', '-q', '-At'];
  Object.keys(vars || {}).forEach(k => args.push('-v', k + '=' + vars[k]));
  if (input) { args.push('-f', '-'); return execFileSync('psql', args, { input, encoding: 'utf8' }).trim(); }
  args.push('-c', sql); return execFileSync('psql', args, { encoding: 'utf8' }).trim();
}
function accion(clave, acc, args) {
  return JSON.parse(psql(DB, null, { c: clave, a: acc, g: JSON.stringify(args || {}) }, "select public.ia_accion(:'c', :'a', :'g'::jsonb);"));
}
function prepararBase() {
  psql('postgres', 'drop database if exists ' + DB);
  psql('postgres', 'create database ' + DB);
  psql(DB, `do $r$ begin
      begin create role anon nologin; exception when duplicate_object then null; end;
      begin create role authenticated nologin; exception when duplicate_object then null; end;
      begin create role service_role nologin bypassrls; exception when duplicate_object then null; end;
    end $r$; create schema if not exists extensions;`);
  execFileSync('psql', ['-h', SOCK, '-U', 'postgres', '-d', DB, '-v', 'ON_ERROR_STOP=1', '-q', '-f', path.join(__dirname, '../sql/001_incidencias_arrastres.sql')]);
  psql(DB, `grant usage on schema extensions to service_role; update incarr.config set clave_hash = extensions.crypt('${CLAVE}', extensions.gen_salt('bf', 10)) where id = 1;`);
}

/* ───────── hoja simulada ───────── */
const NC = 26;
class Rango {
  constructor(h, fila, col, nf, nc, filaEntera) { this.h = h; this.fila = fila; this.col = col; this.nf = nf; this.nc = nc; this.filaEntera = !!filaEntera; }
  getRow() { return this.fila; } getSheet() { return this.h; }
  getValues() { const o = []; for (let i = 0; i < this.nf; i++) { const r = this.h.rows[this.fila - 1 + i] || []; const f = []; for (let j = 0; j < this.nc; j++) f.push(r[this.col - 1 + j] === undefined ? '' : r[this.col - 1 + j]); o.push(f); } return o; }
  getValue() { return this.getValues()[0][0]; }
  setValues(m) {
    if (this.h.fallaCodigo && m[0][0] === this.h.fallaCodigo) throw new Error('fallo simulado al escribir ' + m[0][0]);
    assert.strictEqual(m.length, this.nf, 'setValues: filas'); assert.strictEqual(m[0].length, this.nc, 'setValues: columnas');
    for (let i = 0; i < this.nf; i++) { while (this.h.rows.length < this.fila + i) this.h.rows.push(new Array(NC).fill('')); for (let j = 0; j < this.nc; j++) this.h.rows[this.fila - 1 + i][this.col - 1 + j] = m[i][j]; }
    return this;
  }
  setValue(v) { return this.setValues([[v]]); }
  copyTo(dest, tipo) { this.h.copias.push({ de: this.fila, a: dest.fila, tipo }); return this; }
  addDeveloperMetadata(k, v) {
    if (this.h.metaRoto) throw new Error('metadatos rotos (simulado)');
    if (!this.filaEntera) throw new Error('Invalid argument: el metadato solo va en filas o columnas enteras');
    this.h.meta.push({ key: k, value: v, fila: this.fila });
  }
}
class Hoja {
  constructor(ss, nombre, id, filas) { this.ss = ss; this.nombre = nombre; this.id = id; this.rows = filas.map(f => { const r = f.slice(); while (r.length < NC) r.push(''); return r; }); this.meta = []; this.copias = []; this.metaRoto = false; }
  getLastRow() { return this.rows.length; } getSheetId() { return this.id; } getParent() { return this.ss; } getMaxColumns() { return NC; }
  insertRowBefore(n) { this.rows.splice(n - 1, 0, new Array(NC).fill('')); this.meta.forEach(m => { if (m.fila >= n) m.fila++; }); }
  getRange(a, b, c, d) {
    if (typeof a === 'string') { const m = a.match(/^(\d+):(\d+)$/); assert(m, 'A1 no soportado en la simulación: ' + a); return new Rango(this, +m[1], 1, +m[2] - +m[1] + 1, NC, true); }
    return new Rango(this, a, b, c || 1, d || 1, false);
  }
}
class Libro {
  constructor() { this.hojas = []; this.sig = 1; }
  getSheetByName(n) { return this.hojas.find(h => h.nombre === n) || null; }
  getSpreadsheetTimeZone() { return 'Europe/Madrid'; }
  insertSheet(n) { const h = new Hoja(this, n, 1000 + this.sig++, []); h.metaRoto = !!this.metaRoto; this.hojas.push(h); return h; }
  deleteSheet(h) { this.hojas = this.hojas.filter(x => x !== h); }
  createDeveloperMetadataFinder() {
    const ss = this, f = {};
    const b = { withKey(k) { f.key = k; return b; }, withValue(v) { f.value = v; return b; },
      find() { const o = []; ss.hojas.forEach(h => h.meta.forEach(m => { if (m.key === f.key && m.value === f.value) o.push({ getLocation: () => ({ getLocationType: () => 'ROW', getRow: () => new Rango(h, m.fila, 1, 1, NC, true), getSheet: () => h }) }); })); return o; } };
    return b;
  }
}

function cargarGs(libro, opciones) {
  const props = {}, disparadores = [];
  let fetchHook = null;
  const sandbox = {
    SpreadsheetApp: { getActiveSpreadsheet: () => libro, getUi: () => { throw new Error('sin interfaz en la prueba'); },
      CopyPasteType: { PASTE_FORMAT: 'FORMATO', PASTE_DATA_VALIDATION: 'VALIDACION' }, DeveloperMetadataLocationType: { ROW: 'ROW' } },
    PropertiesService: { getScriptProperties: () => ({ getProperty: k => (k in props ? props[k] : null), setProperty: (k, v) => { props[k] = v; } }) },
    LockService: { getScriptLock: () => ({ tryLock: () => true, releaseLock: () => {} }) },
    Utilities: {
      formatDate: (d, tz, fmt) => { assert.strictEqual(fmt, 'yyyy-MM-dd'); return new Intl.DateTimeFormat('en-CA', { timeZone: tz, year: 'numeric', month: '2-digit', day: '2-digit' }).format(d); },
      parseDate: (s, tz, fmt) => { assert.strictEqual(fmt, 'yyyy-MM-dd'); const m = s.match(/^(\d{4})-(\d{2})-(\d{2})$/); assert(m, 'fecha mala: ' + s); return new Date(+m[1], +m[2] - 1, +m[3]); }
    },
    UrlFetchApp: { fetch: (url, o) => {
      if (fetchHook) { const r = fetchHook(url, o); if (r) return r; }
      const c = JSON.parse(o.payload);
      const j = accion(c.clave, c.accion, c.args);
      const status = j.ok === false && (j.codigo === 'clave' || j.codigo === 'sin_clave') ? 401 : 200;
      return { getContentText: () => JSON.stringify(j), getResponseCode: () => status };
    } },
    ScriptApp: {
      getProjectTriggers: () => disparadores.slice(),
      deleteTrigger: t => { disparadores.splice(disparadores.indexOf(t), 1); },
      newTrigger: h => { const t = { getHandlerFunction: () => h }; return { timeBased: () => ({ everyMinutes: n => ({ create: () => { t.cada = n; disparadores.push(t); return t; } }) }) }; }
    },
    Logger: { log: x => { if (process.env.VERBOSO) console.log('   [log] ' + x); } },
    console, Date
  };
  vm.createContext(sandbox);
  vm.runInContext(fs.readFileSync(process.env.GS || path.join(__dirname, '../hoja/EspejoHoja.gs'), 'utf8'), sandbox, { filename: 'EspejoHoja.gs' });
  sandbox.__props = props; sandbox.__disparadores = disparadores; sandbox.__setFetchHook = f => { fetchHook = f; };
  return sandbox;
}

/* ───────── datos de la hoja (copiados de la forma real de la hoja; sin datos reales de nadie más) ───────── */
const D = (s) => { const [d, m, a] = s.split('/').map(Number); return new Date(a, m - 1, d); };
const RUTA_F = 'Enlaza2 -> Reclamaciones/Información -> Soporte documentado no conforme (texto completo de ejemplo)';
const RUTA_S = 'Enlaza2 -> Reclamaciones/Información -> Soporte sin documentación (texto completo de ejemplo)';
const RUTA_C = 'Enlaza2 -> Reclamaciones/Información -> Mercancía cruzada. (Fotos) (texto completo de ejemplo)';
const fila = (id, f, jefe, tienda, tipo, plat, ruta, ped, flete, fotos, com, reg, ninc, exp, fict, env, fcor) =>
  [id, D(f), jefe, tienda, tipo, plat, ruta, ped, flete, fotos, com, reg, ninc, exp, fict, env, fcor ? D(fcor) : ''];
function libroInicial() {
  const ss = new Libro();
  const h = new Hoja(ss, 'INC', 1, [
    ['ID', 'FechaHora', 'Jefe', 'Tienda', 'Tipo', 'Plataforma', 'Procedimiento', 'Pedido', 'Flete', 'Enlace Carpeta Fotos', 'Comentario', 'INC.Registrada', 'Nº INC', 'Hay que expedir?', 'Flete Fict', 'Enviar Correo', 'Fecha Correo'],
    fila('INC-0013', '3/12/2026', 'Fran', 'Málaga', 'Soporte faltante', 'Valencia', RUTA_F, 10000463, 2000041, 'https://drive.google.com/drive/folders/ejemplo1', '', false, '', 'No', '', false, ''),
    fila('INC-0012', '2/12/2026', 'Fran', 'Marbella', 'Soporte sobrante', 'Valencia', RUTA_S, 10000257, 2000888, 'https://drive.google.com/drive/folders/ejemplo2', 'Viene en documentación', true, 'INC0000269', 'No', '', false, ''),
    fila('INC-0011', '2/12/2026', 'Fran', 'Málaga', 'Soporte faltante', 'Valencia', RUTA_F, 10000763, 2000988, 'https://drive.google.com/drive/folders/ejemplo2', '', true, 'INC0000265', 'Si', 97981, false, '2/12/2026'),
    fila('INC-0002', '30/11/2026', 'Fran', 'Otros', 'Mercancía cruzada', 'Otros', RUTA_C, 10000043, 1, 'https://drive.google.com/drive/folders/ejemplo4', 'Es de otra tienda, pedir cartela para 6 palets', true, 'ENVIADO CORREO A TIENDA', 'No', '', false, ''),
    fila('INC-0001', '27/11/2026', 'Dani.A', 'Mijas', 'Soporte faltante', 'Torija', RUTA_F, 10000032, 2000915, 'https://drive.google.com/drive/folders/ejemplo5', 'sscc 000000000000000032', true, 'INC0000364', 'Si', 97921, false, '27/11/2026'),
    fila('INC-0582', '6/11/2026', 'Sebas', 'Mijas', 'Soporte faltante', 'Valencia', RUTA_F, '10000611 - 10000923', 2000795, 'https://drive.google.com/drive/folders/ejemplo6', '10000611 - SSCC 5651 10000923 - SSCC 2597', true, 'INC0000719', 'Si', '97567-97576', false, '6/11/2026'),
    fila('INC-0570', '27/10/2026', 'Fran', 'Otros', 'Mercancía cruzada', 'Otros', RUTA_C, 10000054, 1, 'https://drive.google.com/drive/folders/ejemplo7', 'Este pedido proveedor lo hemos recepcionado', true, 'INC0000492', 'No', '', false, ''),
    fila('INC-0570', '27/10/2026', 'Fran', 'Otros', 'Mercancía cruzada', 'Otros', RUTA_C, 87999999, 1, 'https://drive.google.com/drive/folders/ejemplo7', 'Otro con el mismo ID', true, '', 'No', '', false, ''),
    fila('INC-0576', '30/10/2026', 'Sebas', 'Mijas', 'Soporte faltante', 'Torija', RUTA_F, 10000717, 2000412, 'https://drive.google.com/drive/folders/ejemplo8', 'SSCC 000000000000000016', true, 'INC0000255', 'Si', 'NO DEJA EXPEDIR', false, '30/10/2026'),
  ]);
  ss.hojas.push(h);
  return { ss, h };
}

const snap = (h) => JSON.stringify(h.rows);
let fallos = 0, total = 0;
function ok(c, m) { total++; if (!c) { fallos++; console.log('  ✗ ' + m); } else console.log('  ✓ ' + m); }
const iso = (d) => d instanceof Date ? new Intl.DateTimeFormat('en-CA', { timeZone: 'Europe/Madrid' }).format(d) : String(d);

(function main() {
  prepararBase();

  console.log('1. Configuración y autoprueba');
  let { ss, h } = libroInicial();
  let g = cargarGs(ss);
  let sinClave = false; try { g.ia_copiarPendientes(); } catch (e) { sinClave = /ia_configurar/.test(e.message); }
  ok(sinClave, 'sin clave guardada avisa «ejecuta ia_configurar» y no hace nada');
  g.__props.IA_CLAVE = 'clave-mala';
  let malaClave = ''; try { g.ia_copiarPendientes(); } catch (e) { malaClave = e.message; }
  ok(/rechazó/.test(malaClave) && snap(h) === snap(libroInicial().h), 'clave mala: error claro y la hoja intacta («' + malaClave + '»)');
  g.__props.IA_CLAVE = CLAVE;
  const lineas = g.ia_autoprueba();
  ok(lineas.length === 4 && ss.hojas.length === 1, 'autoprueba pasa (4 comprobaciones) y no deja la pestaña temporal');
  const cabMal = libroInicial(); cabMal.h.rows[0][3] = 'Almacén';
  let msgCab = ''; try { cargarGs(cabMal.ss, {}).__props.IA_CLAVE = CLAVE; const gg = cargarGs(cabMal.ss); gg.__props.IA_CLAVE = CLAVE; gg.ia_autoprueba(); } catch (e) { msgCab = e.message; }
  ok(/cabecera/.test(msgCab) && /Almacén/.test(msgCab), 'cabecera cambiada: la autoprueba lo dice');
  const roto = libroInicial(); roto.h.metaRoto = true; roto.ss.metaRoto = true; const gr = cargarGs(roto.ss); gr.__props.IA_CLAVE = CLAVE;
  let msgMeta = ''; try { gr.ia_autoprueba(); } catch (e) { msgMeta = e.message; }
  ok(msgMeta !== '', 'si los metadatos de fila no funcionaran, la autoprueba falla antes de activar nada');

  console.log('2. Cargar el histórico de la hoja a la web');
  const antesImport = snap(h);
  const imp = g.ia_importarHistorico();
  ok(imp.nuevas === 9 && imp.repetidas === 0 && imp.descartadas === 0, 'histórico: 9 nuevas (' + JSON.stringify(imp) + ')');
  ok(snap(h) === antesImport, 'cargar el histórico NO escribe nada en la hoja');
  const imp2 = g.ia_importarHistorico();
  ok(imp2.nuevas === 0 && imp2.repetidas === 9, 'repetirlo no duplica (9 repetidas)');
  ok(accion(CLAVE, 'estado').espejo.pendientes === 0, 'lo importado no queda pendiente de copiar');
  ok(psql(DB, "select ruta from incarr.tipos where clave='faltante'") === RUTA_F, 'la ruta completa de cada tipo se aprende de la hoja');
  ok(psql(DB, "select flete_fict from incarr.incidencias where codigo='INC-0582'") === '97567-97576', 'varios fletes ficticios llegan completos');

  console.log('3. Incidencias nuevas de la web aparecen ARRIBA');
  const hoy = accion(CLAVE, 'estado').hoy;
  const c1 = accion(CLAVE, 'crear', { jefe: 'Fran', tipo: 'faltante', tienda: 'Málaga', plataforma: 'Valencia', pedidos: ['64222500'], flete: '2964100', sscc: ['2450', '2451'], fotos: 'https://drive.google.com/drive/folders/nueva', comentario: 'Falta un palé' });
  const c2 = accion(CLAVE, 'crear', { jefe: 'Sebas', tipo: 'sobrante', tienda: 'Mijas', plataforma: 'Torija', pedidos: ['87000123', '87000124'] });
  ok(c1.ok && c2.ok && c1.incidencia.codigo === 'INC-0014' && c2.incidencia.codigo === 'INC-0015', 'la web numera INC-0014 e INC-0015 (sigue la hoja, que acaba en INC-0013)');
  const previa = JSON.parse(snap(h)); const nFilas = h.rows.length;
  const r1 = g.ia_copiarPendientes();
  ok(r1.insertadas === 2 && r1.actualizadas === 0 && r1.errores.length === 0, 'copia 2 incidencias nuevas: ' + JSON.stringify(r1));
  ok(h.rows.length === nFilas + 2, 'la hoja crece 2 filas');
  ok(h.rows[1][0] === 'INC-0015' && h.rows[2][0] === 'INC-0014', 'lo más reciente arriba: fila 2 = INC-0015, fila 3 = INC-0014');
  ok(JSON.stringify(h.rows.slice(3)) === JSON.stringify(previa.slice(1).map(r => r)) || JSON.stringify(h.rows.slice(3).map(r => r.map(iso))) === JSON.stringify(previa.slice(1).map(r => r.map(iso))), 'las filas que ya había no cambian (solo bajan 2 filas)');
  ok(h.rows[0][0] === 'ID' && h.rows[0][16] === 'Fecha Correo', 'la cabecera no se toca');
  const a = h.rows[2];
  ok(a[0] === 'INC-0014' && iso(a[1]) === hoy && a[1] instanceof Date && a[2] === 'Fran' && a[3] === 'Málaga' && a[4] === 'Soporte faltante' && a[5] === 'Valencia', 'A–F: ID, fecha (tipo fecha), jefe, tienda, tipo y plataforma');
  ok(a[6] === RUTA_F, 'G: la ruta de Enlaza2 del tipo');
  ok(a[7] === '64222500' && a[8] === 2964100 && a[9] === 'https://drive.google.com/drive/folders/nueva', 'H–J: pedido, flete (número) y carpeta de fotos');
  ok(a[10] === 'SSCC 2450 - 2451. Falta un palé', 'K: el SSCC va dentro del comentario, como lo escribís en la hoja («' + a[10] + '»)');
  ok(a[11] === false && a[12] === '' && a[13] === 'Si' && a[14] === '' && a[15] === false && a[16] === '', 'L–Q: sin registrar, expedir «Si» por defecto en faltante, correo sin marcar');
  const b = h.rows[1];
  ok(b[7] === '87000123 - 87000124' && b[8] === 1 && b[13] === 'No' && b[6] === RUTA_S, 'sobrante: dos pedidos con « - », sin flete = 1, expedir «No», ruta de sobrante');
  ok(h.copias.some(c => c.de === 3 && c.a === 2 && c.tipo === 'FORMATO') && h.copias.some(c => c.de === 3 && c.a === 2 && c.tipo === 'VALIDACION'), 'la fila nueva copia el formato y las casillas de la fila de arriba');
  ok(accion(CLAVE, 'estado').espejo.pendientes === 0, 'la web ve 0 pendientes tras la copia');
  const r1b = g.ia_copiarPendientes();
  ok(r1b.insertadas === 0 && r1b.actualizadas === 0, 'repetir la copia no hace nada (idempotente)');

  console.log('3b. Una incidencia que se cierra en la web antes de copiarse');
  const c4 = accion(CLAVE, 'crear', { jefe: 'Dani.A', tipo: 'sobrante', tienda: 'Marbella', plataforma: 'Valencia', pedidos: ['10000555'] });
  accion(CLAVE, 'registrar_inc', { id: c4.incidencia.id, jefe: 'Dani.A', n_inc: 'INC0000555' });
  accion(CLAVE, 'correo', { id: c4.incidencia.id, jefe: 'Dani.A', hecho: true });
  const r1c = g.ia_copiarPendientes();
  const f4 = h.rows[1];
  ok(r1c.insertadas === 1 && f4[0] === 'INC-0016' && f4[11] === true && f4[12] === 'INC0000555' && f4[16] instanceof Date, 'entra ya con Nº INC y fecha de correo (' + f4[0] + ')');
  ok(f4[15] === false, 'y la casilla «Enviar Correo» entra desmarcada aunque el correo ya esté hecho');
  h.rows.splice(1, 1); h.meta = h.meta.filter(m => m.fila !== 2).map(m => (m.fila > 2 ? Object.assign(m, { fila: m.fila - 1 }) : m));   // la quitamos: la usaremos más abajo con otro ID

  console.log('4. Los cambios hechos en la web actualizan SU fila');
  const id14 = c1.incidencia.id;
  accion(CLAVE, 'registrar_inc', { id: id14, jefe: 'Fran', n_inc: 'inc0606300' });
  accion(CLAVE, 'flete_fict', { id: id14, jefe: 'Fran', valor: 'NO DEJA EXPEDIR' });
  accion(CLAVE, 'correo', { id: id14, jefe: 'Fran', hecho: true });
  const nAntes = h.rows.length;
  const r2 = g.ia_copiarPendientes();
  ok(r2.insertadas === 0 && r2.actualizadas === 1 && h.rows.length === nAntes, 'una incidencia con 3 cambios = 1 actualización, sin filas nuevas');
  const a2 = h.rows[2];
  ok(a2[0] === 'INC-0014' && a2[11] === true && a2[12] === 'INC0606300' && a2[13] === 'Si' && a2[14] === 'NO DEJA EXPEDIR', 'L, M, N, O al día');
  ok(a2[16] instanceof Date && iso(a2[16]) === hoy, 'Q: fecha de correo');
  ok(a2[15] === false, 'P «Enviar Correo» sigue desmarcada (nunca se marca desde aquí)');
  h.rows[2][15] = true;   // alguien marca a mano «Enviar Correo» en la hoja
  accion(CLAVE, 'editar', { id: id14, jefe: 'Fran', comentario: 'Editado en la web', sscc: ['9999'] });
  g.ia_copiarPendientes();
  ok(h.rows[2][10] === 'SSCC 9999. Editado en la web' && h.rows[2][16] instanceof Date, 'editar texto lo actualiza y no pierde la fecha de correo');
  ok(h.rows[2][15] === true, 'una casilla «Enviar Correo» marcada a mano en la hoja NO se desmarca al actualizar');
  h.rows[2][15] = false;
  accion(CLAVE, 'deshacer_paso', { id: id14, jefe: 'Fran', paso: 'correo' });
  g.ia_copiarPendientes();
  ok(h.rows[2][16] instanceof Date, 'corregir el correo en la web no borra la fecha que ya hubiera en la hoja (la copia no borra fechas)');

  console.log('5. Cambiar en la web una incidencia antigua de la hoja');
  const idViejo = Number(psql(DB, "select id from incarr.incidencias where codigo='INC-0013'"));
  accion(CLAVE, 'registrar_inc', { id: idViejo, jefe: 'Dani.S', n_inc: 'INC0606400' });
  const nAntes5 = h.rows.length;
  const r3 = g.ia_copiarPendientes();
  const filaVieja = h.rows.findIndex(r => r[0] === 'INC-0013');
  ok(r3.actualizadas === 1 && r3.insertadas === 0 && h.rows.length === nAntes5, 'se actualiza en su fila (la encuentra por ID + fecha), sin duplicarla');
  ok(h.rows[filaVieja][11] === true && h.rows[filaVieja][12] === 'INC0606400' && String(h.rows[filaVieja][7]) === '10000463', 'INC-0013: registrada con su Nº INC');
  ok(h.meta.some(m => m.value === String(idViejo) && m.fila === filaVieja + 1), 'la fila queda marcada para las próximas veces');
  const idDup = Number(psql(DB, "select id from incarr.incidencias where codigo='INC-0570' and pedidos @> array['87999999']"));
  accion(CLAVE, 'editar', { id: idDup, jefe: 'Fran', comentario: 'Segundo INC-0570 corregido' });
  g.ia_copiarPendientes();
  const filasDup = h.rows.filter(r => r[0] === 'INC-0570');
  ok(filasDup.length === 2 && filasDup.find(r => String(r[7]) === '87999999')[10] === 'Segundo INC-0570 corregido' && filasDup.find(r => String(r[7]) === '10000054')[10] === 'Este pedido proveedor lo hemos recepcionado', 'con dos filas con el mismo ID elige la de su pedido y no toca la otra');

  console.log('5b. Expedir en blanco en la hoja se queda en blanco');
  accion(CLAVE, 'importar_hoja', { filas: [{ codigo: 'INC-0020', fecha: '3/12/2026', jefe: 'Fran', tienda: 'Mijas', tipo: 'Soporte faltante', plataforma: 'Valencia', pedido: '10000777', flete: '2000777', inc_registrada: false, expedir: '' }] });
  h.insertRowBefore(2); h.rows[1] = (['INC-0020', D('3/12/2026'), 'Fran', 'Mijas', 'Soporte faltante', 'Valencia', RUTA_F, '10000777', 2000777, '', '', false, '', '', '', false, '']).concat(new Array(NC - 17).fill(''));
  const idBlanco = Number(psql(DB, "select id from incarr.incidencias where codigo='INC-0020'"));
  accion(CLAVE, 'editar', { id: idBlanco, jefe: 'Fran', comentario: 'Aún sin decidir si se expide' });
  g.ia_copiarPendientes();
  const fb = h.rows.find(r => r[0] === 'INC-0020');
  ok(fb[13] === '' && fb[10] === 'Aún sin decidir si se expide', 'N queda en blanco (no se inventa un «Si»)');
  h.rows.splice(1, 1); h.meta = h.meta.filter(m => m.fila !== 2).map(m => (m.fila > 2 ? Object.assign(m, { fila: m.fila - 1 }) : m));

  console.log('6. Si alguien crea una fila a mano con el mismo ID');
  const c3 = accion(CLAVE, 'crear', { jefe: 'Fran', tipo: 'cruzada', tienda: 'Otros', plataforma: 'Otros', pedidos: ['48000999'] });
  const cod3 = c3.incidencia.codigo;
  h.insertRowBefore(2); h.rows[1] = (['' + cod3 + '', D('3/12/2026'), 'Dani.A', 'Mijas', 'Soporte faltante', 'Valencia', RUTA_F, '64000001', 2964200, '', 'Creada a mano', false, '', 'Si', '', false, '']).concat(new Array(NC - 17).fill(''));
  ok(true, 'la hoja ya tiene a mano una fila con el ID ' + cod3 + ' que la web también acaba de crear');
  const manual = JSON.stringify(h.rows[1]);
  g.ia_copiarPendientes();
  ok(h.rows[1][0] === cod3 && h.rows[1][7] === '48000999' && h.rows[2][7] === '64000001' && JSON.stringify(h.rows[2]) === manual, 'la web inserta SU fila nueva y la fila hecha a mano queda intacta debajo');

  console.log('7. Fallos');
  accion(CLAVE, 'editar', { id: id14, jefe: 'Fran', comentario: 'Cambio con la web caída' });
  g.__setFetchHook((url, o) => { const c = JSON.parse(o.payload); if (c.accion === 'pendientes_espejo') return { getContentText: () => '<html>502</html>', getResponseCode: () => 502 }; });
  const f0 = snap(h); let m502 = ''; try { g.ia_copiarPendientes(); } catch (e) { m502 = e.message; }
  ok(/no válida/.test(m502) && snap(h) === f0, 'si la web devuelve basura: error claro y la hoja intacta');
  g.__setFetchHook(null);
  g.__setFetchHook((url, o) => { const c = JSON.parse(o.payload); if (c.accion === 'confirmar_espejo') return { getContentText: () => JSON.stringify({ ok: false, error: 'caído' }), getResponseCode: () => 500 }; });
  let mConf = ''; try { g.ia_copiarPendientes(); } catch (e) { mConf = e.message; }
  g.__setFetchHook(null);
  if (process.env.VERBOSO) console.log('   mConf=', mConf, '| K=', h.rows.find(r => r[0] === 'INC-0014')[10]);
  ok(/caído/.test(mConf) && h.rows.find(r => r[0] === 'INC-0014')[10] === 'SSCC 9999. Cambio con la web caída', 'si falla la confirmación, ya escribió y la web lo seguirá viendo pendiente');
  ok(accion(CLAVE, 'estado').espejo.pendientes >= 1, 'sin confirmar, la web la sigue dando por pendiente');
  const nAntesR = h.rows.length;
  const r4 = g.ia_copiarPendientes();
  ok(r4.insertadas === 0 && r4.actualizadas === 1 && h.rows.length === nAntesR, 'la siguiente vuelta repite sin duplicar filas y confirma');
  ok(accion(CLAVE, 'estado').espejo.pendientes === 0, '0 pendientes al final');

  console.log('7b. Una fila que falla no bloquea a las demás');
  const e1 = accion(CLAVE, 'crear', { jefe: 'Fran', tipo: 'faltante', tienda: 'Málaga', plataforma: 'Valencia', pedidos: ['10000901'] });
  const e2 = accion(CLAVE, 'crear', { jefe: 'Fran', tipo: 'faltante', tienda: 'Mijas', plataforma: 'Valencia', pedidos: ['10000902'] });
  h.fallaCodigo = e1.incidencia.codigo;
  const re = g.ia_copiarPendientes();
  ok(re.errores.length === 1 && /fallo simulado/.test(re.errores[0]) && re.insertadas === 1, 'una sola fila con error, la otra se copia (' + JSON.stringify(re.errores) + ')');
  ok(h.rows.some(r => r[0] === e2.incidencia.codigo) && !h.rows.some(r => r[0] === e1.incidencia.codigo), 'la buena está en la hoja y la mala no');
  ok(accion(CLAVE, 'estado').espejo.pendientes === 1, 'la mala sigue pendiente en la web (se verá el aviso de «copia parada»)');
  h.fallaCodigo = null;
  const re2 = g.ia_copiarPendientes();
  ok(re2.insertadas === 1 && h.rows.some(r => r[0] === e1.incidencia.codigo) && accion(CLAVE, 'estado').espejo.pendientes === 0, 'arreglado el fallo, se copia sola en la vuelta siguiente');

  console.log('8. Una incidencia cambia mientras se copia');
  accion(CLAVE, 'editar', { id: id14, jefe: 'Fran', comentario: 'Primera versión' });
  let tocado = false;
  g.__setFetchHook((url, o) => { const c = JSON.parse(o.payload); if (c.accion === 'confirmar_espejo' && !tocado) { tocado = true; accion(CLAVE, 'editar', { id: id14, jefe: 'Fran', comentario: 'Segunda versión' }); } return null; });
  g.ia_copiarPendientes();
  g.__setFetchHook(null);
  ok(h.rows.find(r => r[0] === 'INC-0014')[10] === 'SSCC 9999. Segunda versión', 'si cambió durante la copia, la vuelta siguiente (misma ejecución) deja la última versión');
  ok(accion(CLAVE, 'estado').espejo.pendientes === 0, 'y no queda nada pendiente');

  console.log('9. Activador');
  ok(g.ia_activar().includes('cada 5 minutos') && g.__disparadores.length === 1, 'activa 1 disparador');
  g.ia_activar();
  ok(g.__disparadores.length === 1 && g.__disparadores[0].cada === 5, 'activar dos veces deja uno solo, cada 5 min');
  g.ia_desactivar();
  ok(g.__disparadores.length === 0, 'desactivar lo quita');

  console.log('10. Metadatos rotos: la copia sigue sin perder datos');
  const rt = libroInicial(); const gt = cargarGs(rt.ss); gt.__props.IA_CLAVE = CLAVE; rt.h.metaRoto = true;
  accion(CLAVE, 'crear', { jefe: 'Fran', tipo: 'faltante', tienda: 'Marbella', plataforma: 'Valencia', pedidos: ['81000777'] });
  const rr = gt.ia_copiarPendientes();
  ok(rr.errores.length === 0 && rr.insertadas >= 1 && rt.h.rows[1][0].indexOf('INC-') === 0, 'aunque no pueda marcar la fila, escribe la incidencia (y la autoprueba ya avisa de ello)');

  console.log('\n' + (fallos ? fallos + ' COMPROBACIONES FALLAN de ' + total : 'TODAS LAS COMPROBACIONES DEL SCRIPT DE LA HOJA EN VERDE (' + total + ')'));
  psql('postgres', 'drop database if exists ' + DB);
  process.exit(fallos ? 1 : 0);
})();
