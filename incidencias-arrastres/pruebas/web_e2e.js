// Prueba de punta a punta de la web de Incidencias de arrastres contra la base REAL (SQL de ../sql) en un Postgres LOCAL.
// El navegador (Playwright) abre ../index.html y las llamadas a la función de borde se desvían aquí: cada una ejecuta
// public.ia_accion en el Postgres local, igual que haría la función de borde en Supabase. No toca producción.
//
// Uso (Postgres local en el socket indicado, con usuario postgres):
//   NODE_PATH=$(npm root -g) PGSOCK=/tmp/pgtest node web_e2e.js            # solo comprobaciones
//   NODE_PATH=$(npm root -g) PGSOCK=/tmp/pgtest SHOTS=/ruta/capturas node web_e2e.js   # y además guarda capturas
const { chromium } = require('playwright');
const { execFileSync } = require('child_process');
const assert = require('assert');
const fs = require('fs');
const path = require('path');
const http = require('http');

const SOCK = process.env.PGSOCK || '/tmp/pgtest';
const DB = 't2';
const SHOTS = process.env.SHOTS || '';
const WEB = path.join(__dirname, '..');
const API = 'https://dbxlrnupiwemnarlxmcv.supabase.co/functions/v1/incidencias-arrastres';
const CLAVE = 'clave-de-prueba-123';

function psql(db, sql, vars, input) {
  const args = ['-h', SOCK, '-U', 'postgres', '-d', db, '-v', 'ON_ERROR_STOP=1', '-q', '-At'];
  Object.keys(vars || {}).forEach(k => args.push('-v', k + '=' + vars[k]));
  if (input) { args.push('-f', '-'); return execFileSync('psql', args, { input, encoding: 'utf8' }).trim(); }
  args.push('-c', sql); return execFileSync('psql', args, { encoding: 'utf8' }).trim();
}
function preparar() {
  psql('postgres', 'drop database if exists ' + DB);
  psql('postgres', 'create database ' + DB);
  psql(DB, `
    do $r$ begin
      begin create role anon nologin; exception when duplicate_object then null; end;
      begin create role authenticated nologin; exception when duplicate_object then null; end;
      begin create role service_role nologin bypassrls; exception when duplicate_object then null; end;
    end $r$;
    create schema if not exists extensions;`);
  execFileSync('psql', ['-h', SOCK, '-U', 'postgres', '-d', DB, '-v', 'ON_ERROR_STOP=1', '-q', '-f', path.join(__dirname, '../sql/001_incidencias_arrastres.sql')]);
  psql(DB, `grant usage on schema extensions to service_role; update incarr.config set clave_hash = extensions.crypt('${CLAVE}', extensions.gen_salt('bf', 10)) where id = 1;`);
  // histórico de ejemplo (DATOS INVENTADOS, solo para ver la web con contenido)
  const filas = [
    ['IA-1', '20/11/2026', '08:40', 'Fran', 'Málaga', 'Valencia', 'Soporte faltante', '64198305', '2000041', 'Falta 1 palé de cerámica', 'Si', '97410', '24/11/2026', true, 'INC0606001'],
    ['IA-2', '20/11/2026', '09:15', 'Dani.A', 'Marbella', 'Torija', 'Soporte sobrante', '87912340 87912341', '2964055', 'Llegan 2 cajas sin documentar', 'No', '', '23/11/2026', true, 'INC0606002'],
    ['IA-3', '24/11/2026', '07:55', 'Sebas', 'Mijas', 'Valencia', 'Mercancía cruzada', '87111222', '2965101', 'Es de Marbella', 'No', '', '', true, 'INC0606010'],
    ['IA-4', '26/11/2026', '10:05', 'Dani.S', 'Málaga', 'Valencia', 'Soporte faltante', '64177001 64177002', '2965480', 'Documentado y no ha llegado', 'Si', 'NO DEJA EXPEDIR', '27/11/2026', true, 'INC0606020'],
    ['IA-5', '27/11/2026', '11:20', 'Fran', 'Marbella', 'Valencia', 'Soporte faltante', '87444555', '2965533', '', 'Si', '', '', true, 'INC0606031'],
    ['IA-6', '01/12/2026', '08:10', 'Dani.A', 'Mijas', 'Torija', 'Soporte sobrante', '87555666', '2966001', 'Sobra un palé de pintura', 'No', '', '', false, ''],
    ['IA-7', '02/12/2026', '09:45', 'Sebas', 'Málaga', 'Torija', 'Mercancía cruzada', '64188123', '2966240', 'Etiqueta de otra tienda', 'No', '', '03/12/2026', true, 'INC0606040'],
    ['IA-8', '02/12/2026', '12:30', 'Fran', 'Otros', 'Otros', 'Soporte faltante', '64199999', '', '', 'Si', '', '', false, ''],
  ].map(f => ({ codigo: f[0], fecha: f[1], hora: f[2], jefe: f[3], tienda: f[4], plataforma: f[5], tipo: f[6], pedido: f[7], flete: f[8], comentario: f[9], expedir: f[10], flete_fict: f[11], fecha_correo: f[12], inc_registrada: f[13], n_inc: f[14], procedimiento: 'Enlaza2 → Reclamaciones → Información (ejemplo)' }));
  const r = JSON.parse(accion(CLAVE, 'importar_hoja', { filas }));
  assert.strictEqual(r.nuevas, 8, 'histórico de ejemplo: ' + JSON.stringify(r));
}
function accion(clave, acc, args) {
  return psql(DB, null, { c: clave == null ? '' : clave, a: acc, g: JSON.stringify(args || {}) }, "select public.ia_accion(:'c', :'a', :'g'::jsonb);");
}
function servirWeb() {
  const tipos = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript', '.svg': 'image/svg+xml', '.png': 'image/png', '.webmanifest': 'application/manifest+json' };
  return new Promise(ok => {
    const s = http.createServer((req, res) => {
      const f = path.join(WEB, req.url.split('?')[0] === '/' ? 'index.html' : req.url.split('?')[0]);
      if (!f.startsWith(WEB) || !fs.existsSync(f)) { res.writeHead(404); return res.end(); }
      res.writeHead(200, { 'Content-Type': tipos[path.extname(f)] || 'application/octet-stream' }); res.end(fs.readFileSync(f));
    }).listen(0, '127.0.0.1', () => ok(s));
  });
}

let falloCount = 0;
const comprobaciones = [];
function ok(cond, msg) { comprobaciones.push([!!cond, msg]); if (!cond) { falloCount++; console.log('  ✗ ' + msg); } else console.log('  ✓ ' + msg); }

(async () => {
  preparar();
  const srv = await servirWeb();
  const URL = 'http://127.0.0.1:' + srv.address().port + '/';
  const browser = await chromium.launch();
  const errs = [];
  async function nuevaPagina(ancho, alto, movil, tema) {
    const ctx = await browser.newContext({ viewport: { width: ancho, height: alto }, deviceScaleFactor: SHOTS ? 2 : 1, isMobile: !!movil, hasTouch: !!movil, serviceWorkers: 'block' });
    await ctx.route(API, async route => {
      const req = route.request();
      if (req.method() === 'OPTIONS') return route.fulfill({ status: 204, headers: { 'access-control-allow-origin': '*', 'access-control-allow-headers': '*' } });
      let cuerpo; try { cuerpo = JSON.parse(req.postData()); } catch (e) { return route.fulfill({ status: 400, body: '{}' }); }
      let data; try { data = JSON.parse(accion(cuerpo.clave, cuerpo.accion, cuerpo.args)); } catch (e) { return route.fulfill({ status: 500, contentType: 'application/json', body: JSON.stringify({ ok: false, codigo: 'servidor', error: 'Error del servidor.' }), headers: { 'access-control-allow-origin': '*' } }); }
      const rechazo = data && data.ok === false ? data.codigo : null;
      const status = rechazo === 'clave' || rechazo === 'sin_clave' ? 401 : rechazo === 'bloqueado' ? 429 : 200;
      route.fulfill({ status, contentType: 'application/json', body: JSON.stringify(data), headers: { 'access-control-allow-origin': '*' } });
    });
    const p = await ctx.newPage();
    p.on('pageerror', e => errs.push('pageerror: ' + e.message));
    p.on('console', m => { if (m.type() === 'error' && !/401|429|Failed to load resource/.test(m.text())) errs.push('console: ' + m.text()); });
    if (tema) await p.addInitScript(t => { try { localStorage.setItem('ia_tema', t); } catch (e) {} }, tema);
    return { ctx, p };
  }
  const shot = async (p, n) => { if (SHOTS) { fs.mkdirSync(SHOTS, { recursive: true }); await p.screenshot({ path: path.join(SHOTS, n + '.png') }); } };
  const desborde = async (p, nom) => {
    const o = await p.evaluate(() => document.documentElement.scrollWidth - window.innerWidth);
    ok(o <= 0, nom + ': sin desborde horizontal (' + o + ' px)');
  };

  console.log('1. Acceso');
  let { ctx, p } = await nuevaPagina(1360, 860);
  await p.goto(URL);
  await p.waitForSelector('#fAcceso');
  ok(true, 'sin clave guardada se pide la clave');
  await p.fill('#inAcceso', 'clave-mala-123'); await p.click('#fAcceso button');
  await p.waitForSelector('.err');
  ok((await p.textContent('.err')).length > 5, 'clave mala: avisa del motivo («' + (await p.textContent('.err')) + '»)');
  ok((await p.$('#fAcceso')) !== null, 'clave mala: sigue en la pantalla de acceso');
  await p.fill('#inAcceso', CLAVE); await p.click('#fAcceso button');
  await p.waitForSelector('[data-jefe]');
  ok(true, 'clave buena: entra y pregunta quién eres');
  ok(!(await p.evaluate(() => document.querySelector('.modal .sheet-h button'))), '«¿Quién eres?» es obligatorio la primera vez (sin botón de cerrar)');
  await shot(p, '0-quien-eres');
  await p.click('[data-jefe="Fran"]');
  await p.waitForSelector('.card');
  ok((await p.$$('.card')).length === 8, 'lista con las 8 incidencias del histórico de ejemplo');
  ok((await p.textContent('#whoN')) === 'Fran', 'arriba aparece «Fran»');
  const kp = await p.$$eval('.kpi b', e => e.map(x => x.textContent));
  const dbk = psql(DB, "select count(*) filter (where incarr.estado_de(i)='enlaza'), count(*) filter (where incarr.estado_de(i)='exp'), count(*) filter (where incarr.estado_de(i)='correo'), count(*) filter (where incarr.estado_de(i)='ok') from incarr.incidencias i").split('|');
  ok(JSON.stringify(kp) === JSON.stringify(dbk), 'KPI de la web == estado calculado en la base: ' + kp.join('/') + ' vs ' + dbk.join('/'));
  await desborde(p, 'lista escritorio');
  await shot(p, '1-lista-escritorio-oscuro');
  const urlK = URL + '?k=' + encodeURIComponent(CLAVE);
  await p.goto(urlK);
  await p.waitForSelector('.card');
  ok(!/k=/.test(p.url()), 'la clave del enlace se quita de la barra de direcciones');
  await ctx.close();

  console.log('2. Entrar con enlace (?k=) y recordar jefe');
  ({ ctx, p } = await nuevaPagina(1360, 860));
  await p.goto(urlK);
  await p.waitForSelector('[data-jefe]');
  await p.click('[data-jefe="Dani.S"]');
  await p.waitForSelector('.card');
  await p.reload(); await p.waitForSelector('.card');
  ok((await p.$('[data-jefe]')) === null && (await p.textContent('#whoN')) === 'Dani.S', 'al recargar recuerda clave y jefe (no vuelve a preguntar)');

  console.log('3. Nueva incidencia (formulario)');
  await p.click('#nueva');
  await p.waitForSelector('.modal .tile');
  ok((await p.getAttribute('.sheet-f .btn.primary', 'disabled')) !== null, 'sin datos el botón Guardar está desactivado');
  ok(/Falta/.test(await p.textContent('.sheet-f .need')), 'el pie dice qué falta');
  await p.click('[data-set="tipo"][data-v="faltante"]');
  await p.click('[data-set="tienda"][data-v="Málaga"]');
  await p.click('[data-set="plat"][data-v="Valencia"]');
  await p.fill('#inPed', '64200111'); await p.press('#inPed', 'Enter');
  await p.fill('#inPed', '64200112 ,64200111'); await p.press('#inPed', 'Enter');
  ok((await p.$$('.multi .tok')).length === 2, 'pedidos como fichas, sin repetir (2)');
  await p.fill('#inFlete', '29a67001');
  ok((await p.inputValue('#inFlete')) === '2967001', 'el flete solo admite números');
  await p.fill('#inSscc', '2450'); await p.press('#inSscc', 'Enter');
  await p.fill('#inFotos', 'https://drive.google.com/drive/folders/prueba');
  await p.fill('#inCom', 'Falta un palé de cerámica en el muelle 3');
  ok((await p.getAttribute('.sheet-f .btn.primary', 'disabled')) === null, 'con los datos el botón se activa');
  ok(/INC-0014/.test(await p.textContent('.sheet-f .need')), 'anuncia el código INC-0014');
  await shot(p, '3-nueva-incidencia-escritorio');
  await p.click('.sheet-f .btn.primary');
  await p.waitForSelector('#detalle');
  ok((await p.textContent('#detalle h2')) === 'INC-0014', 'se guarda y se abre su detalle (INC-0014)');
  const fila = psql(DB, "select jefe||'|'||tienda||'|'||plataforma||'|'||array_to_string(pedidos,',')||'|'||flete||'|'||array_to_string(sscc,',')||'|'||hay_que_expedir||'|'||espejo from incarr.incidencias where codigo='INC-0014'");
  ok(fila === 'Dani.S|Málaga|Valencia|64200111,64200112|2967001|2450|true|pendiente', 'en la base: ' + fila);
  ok((await p.textContent('.step.now b')) === 'Registrar en Enlaza2', 'paso en curso = Registrar en Enlaza2');
  await shot(p, '2-detalle-escritorio-oscuro');

  console.log('4. Los tres pasos');
  await p.fill('#inInc', 'inc0606100'); await p.click('[data-act="inc"]');
  await p.waitForSelector('.step.done');
  ok(psql(DB, "select n_inc from incarr.incidencias where codigo='INC-0014'") === 'INC0606100', 'paso 1: guarda el Nº INC en mayúsculas');
  ok((await p.textContent('.step.now b')) === '¿Hay que expedir?', 'ahora toca el paso 2');
  ok((await p.$('#inFict')) !== null, 'faltante: pide flete ficticio (expedir = sí por defecto)');
  await p.click('[data-act="nodeja"]');
  await p.waitForFunction(() => document.querySelectorAll('.step.done').length === 2);
  const nd = psql(DB, "select hay_que_expedir||'|'||flete_fict from incarr.incidencias where codigo='INC-0014'");
  ok(nd === 'true|NO DEJA EXPEDIR', '«No deja expedir»: expedir sigue en sí y flete ficticio = NO DEJA EXPEDIR (' + nd + ')');
  ok((await p.textContent('.step.now b')) === 'Correo a la tienda', 'ahora toca el correo');
  await p.click('[data-act="correo"]');
  await p.waitForFunction(() => document.querySelectorAll('.step.done').length === 3);
  ok(psql(DB, "select estado from (select incarr.estado_de(i) estado from incarr.incidencias i where codigo='INC-0014') x") === 'ok', 'tres pasos hechos => cerrada en la base');
  ok((await p.$$eval('.card', c => c.some(x => /Cerrada/.test(x.textContent)))) , 'la tarjeta pasa a «Cerrada»');
  const hist = await p.$$eval('.hist > div', d => d.length);
  ok(hist >= 4, 'historial con ' + hist + ' anotaciones (creada + 3 pasos)');
  await shot(p, '3b-detalle-cerrada');
  await p.click('[data-paso="correo"]');
  await p.waitForFunction(() => document.querySelectorAll('.step.done').length === 2);
  ok(psql(DB, "select fecha_correo is null from incarr.incidencias where codigo='INC-0014'") === 't', 'corregir el paso 3 desmarca el correo');
  await p.click('[data-act="correo"]'); await p.waitForFunction(() => document.querySelectorAll('.step.done').length === 3);

  console.log('5. Sobrante / No expedir / editar');
  await p.click('#nueva'); await p.waitForSelector('.modal .tile');
  await p.click('[data-set="tipo"][data-v="sobrante"]'); await p.click('[data-set="tienda"][data-v="Mijas"]'); await p.click('[data-set="plat"][data-v="Torija"]');
  ok(/No, por defecto/.test(await p.textContent('.auto')), 'sobrante: el recuadro dice «No, por defecto»');
  await p.fill('#inPed', '87000123'); await p.press('#inPed', 'Enter');
  await p.click('.sheet-f .btn.primary'); await p.waitForSelector('#detalle h2');
  ok((await p.textContent('#detalle h2')) === 'INC-0015', 'segunda incidencia: INC-0015');
  await p.click('[data-act="incsin"]'); await p.waitForFunction(() => document.querySelectorAll('.step.done').length === 2);
  ok(true, 'registrada «sin número» y como no hay que expedir el paso 2 queda hecho solo');
  await p.click('[data-act="editar"]'); await p.waitForSelector('.modal .tile');
  ok((await p.getAttribute('.sheet-f .btn.primary', 'disabled')) !== null, 'editar sin cambios: Guardar desactivado');
  await p.fill('#inCom', 'Sobra un palé de pintura'); await p.click('.sheet-f .btn.primary');
  await p.waitForFunction(() => !document.querySelector('.modal'));
  ok(psql(DB, "select comentario from incarr.incidencias where codigo='INC-0015'") === 'Sobra un palé de pintura', 'editar: guarda el comentario');
  ok((await p.$$eval('.hist span', s => s.some(x => /Editada: comentario/.test(x.textContent)))), 'editar: queda en el historial');

  console.log('6. Buscar y filtrar');
  await p.fill('#q', '64198305');
  await p.waitForFunction(() => document.querySelectorAll('.card').length === 1);
  ok(true, 'buscar por pedido deja 1 incidencia');
  await p.fill('#q', '');
  await p.click('[data-ft="cruzada"]');
  ok((await p.$$('.card')).length === 2, 'filtro «Cruzada»: 2');
  await p.click('[data-ft=""]'); await p.click('[data-fs="Marbella"]');
  ok((await p.$$('.card')).length === 2, 'filtro «Marbella»: 2');
  await p.click('[data-fs="Marbella"]');
  await p.click('[data-kpi="enlaza"]');
  const enl = await p.$$eval('.card', c => c.length);
  ok(enl === parseInt(psql(DB, "select count(*) from incarr.incidencias i where incarr.estado_de(i)='enlaza'"), 10), 'KPI «Sin registrar en Enlaza2» filtra (' + enl + ')');
  await p.click('[data-kpi="enlaza"]');

  console.log('7. Resumen y Ajustes');
  await p.click('[data-tab="res"]'); await p.waitForSelector('.weeks');
  ok((await p.$$('.hb')).length >= 3, 'Resumen con barras por tipo, tienda y jefe');
  await shot(p, '7-resumen-escritorio-oscuro');
  await p.click('[data-tab="aju"]'); await p.waitForSelector('#ruta-faltante');
  await p.fill('#ruta-faltante', 'Enlaza2 -> Reclamaciones -> Soporte faltante (ruta nueva)'); await p.click('[data-gt="faltante"]');
  await p.waitForSelector('.toast');
  ok(psql(DB, "select ruta from incarr.tipos where clave='faltante'").includes('ruta nueva'), 'Ajustes: guarda la ruta de Enlaza2');
  await shot(p, '8-ajustes');
  await p.click('[data-tab="inc"]'); await p.waitForSelector('.card'); await p.click('.card >> nth=0');
  await p.waitForSelector('.route');
  ok(true, 'el detalle ya enseña la ruta de Enlaza2 del tipo');

  console.log('8. Cambiar la clave');
  await p.click('[data-tab="aju"]'); await p.waitForSelector('#inClave');
  await p.fill('#inClave', 'corta'); await p.click('[data-act-aju="clave"]');
  ok(/8 caracteres/.test(await p.textContent('.toast')), 'clave de menos de 8 caracteres: avisa y no la cambia');
  await p.fill('#inClave', 'otra-clave-nueva-456'); await p.click('[data-act-aju="clave"]');
  await p.waitForFunction(() => /Clave cambiada/.test(document.querySelector('.toast') ? document.querySelector('.toast').textContent : ''));
  await p.click('[data-tab="inc"]'); await p.waitForSelector('.card');
  ok(true, 'tras cambiarla, esta sesión sigue funcionando con la nueva');
  await ctx.close();
  ({ ctx, p } = await nuevaPagina(1360, 860));
  await p.goto(URL + '?k=' + encodeURIComponent(CLAVE));
  await p.waitForSelector('.err');
  ok(true, 'la clave vieja ya no entra');
  await ctx.close();
  accion('otra-clave-nueva-456', 'cambiar_clave', { nueva: CLAVE });

  console.log('9. Móvil (390 px), claro');
  ({ ctx, p } = await nuevaPagina(390, 844, true, 'light'));
  await p.goto(urlK); await p.waitForSelector('[data-jefe]'); await p.click('[data-jefe="Sebas"]'); await p.waitForSelector('.card');
  await desborde(p, 'lista móvil');
  await shot(p, '4-lista-movil-claro');
  await p.click('.card >> nth=0'); await p.waitForSelector('#detalle');
  await p.waitForTimeout(400);
  await desborde(p, 'detalle móvil');
  ok((await p.evaluate(() => { const d = document.getElementById('detalle'); return d.scrollWidth - d.clientWidth; })) <= 0, 'detalle móvil: sin desborde interno');
  await shot(p, '5-detalle-movil-claro');
  await p.click('.d-close');
  await p.click('#fab'); await p.waitForSelector('.modal .tile');
  await desborde(p, 'nueva móvil');
  await shot(p, '6-nueva-movil-claro');
  await ctx.close();

  console.log('10. Sin conexión / error del servidor');
  ({ ctx, p } = await nuevaPagina(1360, 860));
  await p.goto(urlK); await p.waitForSelector('[data-jefe]'); await p.click('[data-jefe="Fran"]'); await p.waitForSelector('.card');
  await ctx.route(API, r => r.abort());
  await p.click('.card >> nth=0'); await p.waitForSelector('#detalle');
  await p.fill('#inInc, #inFict', '').catch(() => {});
  await p.click('[data-act="correo"], [data-act="incsin"]').catch(() => {});
  await p.waitForSelector('.toast.bad');
  ok(/conexión/.test(await p.textContent('.toast')), 'sin conexión al guardar: avisa «' + (await p.textContent('.toast')) + '» y no rompe la pantalla');
  await ctx.close();

  console.log('\nErrores de página/consola: ' + (errs.length ? '\n' + errs.join('\n') : 'ninguno'));
  ok(errs.length === 0, 'sin errores de JavaScript en ninguna pantalla');
  await browser.close(); srv.close();
  psql('postgres', 'drop database if exists ' + DB);
  console.log('\n' + (falloCount ? falloCount + ' COMPROBACIONES FALLAN de ' + comprobaciones.length : 'TODAS LAS COMPROBACIONES DE LA WEB EN VERDE (' + comprobaciones.length + ')'));
  process.exit(falloCount ? 1 : 0);
})().catch(e => { console.error(e); process.exit(2); });
