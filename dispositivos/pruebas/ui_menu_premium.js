// Prueba de la web (Chromium sin cabeza, con Playwright) del menú «premium» al tocar una máquina (coger / dejar / pasar), de la elección
// de persona (búsqueda, filtro por grupo, recientes, nota opcional) y del diseño en horizontal (controles arriba y cuadros a todo el ancho).
// La función de borde se simula (sin Supabase): solo se comprueba la pantalla y lo que manda al servidor.
// Uso: node dispositivos/pruebas/ui_menu_premium.js   (necesita Playwright)
const { chromium } = require('playwright');
const path = require('path');
const fs = require('fs');
const assert = require('assert');

const API = 'https://dbxlrnupiwemnarlxmcv.supabase.co/functions/v1/dispositivos';
const U = (n) => '00000000-0000-4000-8000-0000000000' + String(n).padStart(2, '0');

function estadoInicial() {
  const base = { activo: true, tiene: null, desde: null, fuera: false, fuera_motivo: null, fuera_desde: null, estado: 'operativo', estado_nota: null, estado_desde: null, enlazado: true, pendiente_cs: false };
  const mk = (n, nombre, extra) => Object.assign({}, base, { id: U(n), nombre, grupo: 'Máquina', serie: 'S' + n }, extra || {});
  const hace = (min) => new Date(Date.now() - min * 60000).toISOString();
  const pers = (id, nombre, grupo) => ({ id, nombre, grupo, activo: true });
  return {
    ok: true, ahora: new Date().toISOString(), con_pin: true,
    dispositivos: [
      mk(1, '#1 Carretilla Linde'), mk(2, '#2 Apilador Still'), mk(3, '#3 Transpaleta Linde'),
      mk(4, '#4 Retráctil Linde', { tiene: 'Beto Operario', desde: hace(90) }),
      mk(5, '#5 Torito pequeño'), mk(6, '#6 Carretilla Still'), mk(7, '#7 Retráctil Still'), mk(8, '#8 Torito grande')
    ],
    personas: [pers('j1', 'Ana Jefa', 'Jefe'), pers('j2', 'Luis Jefe', 'Jefe'), pers('j3', 'Marta Jefa', 'Jefe'),
      pers('o1', 'Beto Operario', 'Operario'), pers('o2', 'Carla Mozo', 'Operario'), pers('o3', 'Diego Mozo', 'Operario'),
      pers('o4', 'Elena Vidal', 'Operario'), pers('o5', 'Fran Ortega', 'Operario'),
      pers('o6', 'Francisco Javier Sanza Velasco', 'Operario'), pers('o7', 'Antonio Javier Sanchez Iglesias', 'Operario')],
    avisos: []
  };
}

(async () => {
  const man = JSON.parse(fs.readFileSync(path.resolve(__dirname, '../manifest.webmanifest'), 'utf8'));
  assert.strictEqual(man.orientation, 'any', 'el manifiesto no puede fijar la orientación (con «portrait» la app instalada se queda en vertical)');

  const navegador = await chromium.launch();
  const ctx = await navegador.newContext({ viewport: { width: 1280, height: 720 }, hasTouch: false });
  const page = await ctx.newPage();
  const errores = [];
  page.on('pageerror', (e) => errores.push(e.message));
  const est = estadoInicial();
  const llamadas = [];
  await page.route(API, async (route) => {
    const c = JSON.parse(route.request().postData());
    llamadas.push(c);
    const a = c.args || {};
    const d = est.dispositivos.find((x) => x.id === a.dispositivo_id);
    if (c.accion === 'coger' && d) { d.tiene = a.persona; d.desde = new Date().toISOString(); }
    if (c.accion === 'dejar' && d) { d.tiene = null; d.desde = null; }
    if (c.accion === 'pasar' && d) { d.tiene = a.para; d.desde = new Date().toISOString(); }
    await route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify(c.accion === 'estado' || ['coger', 'dejar', 'pasar'].includes(c.accion) ? Object.assign({}, est, { ahora: new Date().toISOString() }) : { ok: true }) });
  });
  await page.addInitScript(() => { try { localStorage.setItem('rd_clave', 'clave-de-prueba'); } catch (e) {} });
  await page.goto('file://' + path.resolve(__dirname, '../index.html'));
  await page.waitForSelector('.cuadro');
  // Cerca del fin de turno la web abre sola un aviso de «Cierre de turno» (depende de la hora del reloj): se cierra para que la prueba no dependa de ella.
  await page.waitForTimeout(500);
  if (await page.locator('.kback').count()) await page.locator('.kback .fila-botones .btn', { hasText: /cerrar/i }).first().click();
  await page.waitForFunction(() => !document.querySelector('.kback'));

  const cuadro = (n) => page.locator('.cuadro', { hasText: '#' + n }).first();
  const quitarCartel = async () => { if (await page.locator('.cartel').count()) { await page.locator('.cartel').click(); await page.waitForTimeout(100); } };
  const visibles = () => page.locator('.kmodal .btn-operario:visible').count();

  // 1) Horizontal: los controles van arriba y los cuadros usan todo el ancho
  const seccion = await page.locator('.seccion').first().boundingBox();
  const primero = await cuadro(1).boundingBox();
  assert(seccion.y + seccion.height <= primero.y, 'Máquinas/Dispositivos van encima de los cuadros, no a la izquierda');
  const lado = await page.locator('.ahora-lado').boundingBox();
  assert(lado.width > 1000, 'los controles ocupan todo el ancho (no una columna lateral): ' + lado.width);
  const columnas = await page.evaluate(() => getComputedStyle(document.querySelector('.tablero')).gridTemplateColumns.split(' ').length);
  assert(columnas >= 6, 'con 1280 px caben al menos 6 cuadros por fila: ' + columnas);
  assert(await page.evaluate(() => document.documentElement.scrollWidth <= document.documentElement.clientWidth), 'sin scroll horizontal');

  // 2) Tocar una máquina libre: menú premium con cabecera, persona, filtros y nota opcional
  await cuadro(1).click();
  await page.waitForSelector('.kmodal.prem');
  assert(/Coger/.test(await page.locator('.kmodal h3').innerText()), 'el título es «Coger»');
  assert(await page.locator('.pm-cab .pm-ico svg').count() === 1, 'la cabecera lleva su icono');
  assert(/#1 Carretilla Linde/.test(await page.locator('.pm-cab').innerText()), 'la cabecera dice qué máquina es');
  assert(/¿Quién eres\?/.test(await page.locator('.kmodal').innerText()), 'pregunta «¿Quién eres?»');
  assert.strictEqual(await page.locator('.kmodal input[type=search]').count(), 1, 'con más de 6 personas hay buscador');
  assert.strictEqual(await page.locator('.pm-filtros button').count(), 3, 'filtros Todos / Jefes / Operarios');
  assert(await page.locator('.pers-av .ini').first().innerText() !== '', 'cada persona lleva sus iniciales');
  assert(!(await page.locator('#notaMov').isVisible()), 'la nota es opcional: empieza plegada');
  assert(await page.locator('.pm-addnota').isVisible(), 'hay un botón «Añadir nota»');
  assert(await page.locator('.kmodal .fila-botones .btn:not(.borde)').isDisabled(), 'sin elegir persona, el botón principal no hace nada');
  assert.strictEqual(await visibles(), 10, 'se ven las 10 personas');

  // 2b) La pantalla de coger ocupa todo el ancho y los nombres (largos) salen enteros
  const medidas = async () => { await page.waitForTimeout(350); return page.evaluate(() => {
    const vp = { w: window.innerWidth, h: window.innerHeight };
    const m = document.querySelector('.kmodal').getBoundingClientRect();
    const mal = [];
    document.querySelectorAll('.kmodal .btn-operario.pers').forEach((b) => {
      const n = b.querySelector('.pers-nom'); const cs = getComputedStyle(n);
      const rb = b.getBoundingClientRect(), rn = n.getBoundingClientRect();
      if (cs.webkitLineClamp !== 'none' || cs.overflow !== 'visible' || n.scrollHeight > n.clientHeight + 1 || n.scrollWidth > n.clientWidth + 1 || rn.right > rb.right + 1 || rn.bottom > rb.bottom + 1) mal.push(n.textContent);
    });
    return { vp, ancho: m.width, alto: m.height, mal };
  }); };
  let med = await medidas();
  assert(med.ancho >= med.vp.w - 20, 'el menú de coger ocupa todo el ancho: ' + med.ancho + ' de ' + med.vp.w);
  assert.deepStrictEqual(med.mal, [], 'ningún nombre se corta: ' + med.mal.join(' | '));
  assert(await page.locator('.pm-pers .pers-nom', { hasText: 'Francisco Javier Sanza Velasco' }).count() === 1, 'el nombre largo sale entero');

  // 3) Buscar y filtrar por grupo
  await page.locator('.kmodal input[type=search]').fill('luis');
  assert.strictEqual(await visibles(), 1, 'buscar «luis» deja una persona');
  await page.locator('.kmodal input[type=search]').fill('zzz');
  assert(await page.locator('.pm-vacio').isVisible(), 'sin resultados avisa');
  await page.locator('.kmodal input[type=search]').fill('');
  await page.locator('.pm-filtros button', { hasText: 'Jefes' }).click();
  assert.strictEqual(await visibles(), 3, 'el filtro «Jefes» deja los 3 jefes');
  await page.locator('.pm-filtros button', { hasText: 'Todos' }).click();
  assert.strictEqual(await visibles(), 10, '«Todos» los devuelve');

  // 4) Elegir persona + nota → llega bien al servidor
  await page.locator('.btn-operario', { hasText: 'Diego Mozo' }).click();
  assert(await page.locator('.btn-operario.activo', { hasText: 'Diego Mozo' }).count() === 1, 'la persona elegida queda marcada');
  assert(/Coger como Diego Mozo/.test(await page.locator('.kmodal .fila-botones .btn:not(.borde)').innerText()), 'el botón dice «Coger como Diego Mozo»');
  await page.locator('.pm-addnota').click();
  await page.locator('#notaMov').fill('para el muelle 3');
  await page.locator('.kmodal .fila-botones .btn:not(.borde)').click();
  await page.waitForFunction(() => !document.querySelector('.kmodal'));
  const coger = llamadas.filter((x) => x.accion === 'coger').pop();
  assert(coger && coger.args.persona === 'Diego Mozo' && coger.args.nota === 'para el muelle 3' && coger.args.dispositivo_id === U(1), 'payload de coger: ' + JSON.stringify(coger));
  await quitarCartel();

  // 5) Recientes: quien acaba de coger sale el primero y no se repite más abajo
  await cuadro(5).click();
  await page.waitForSelector('.kmodal.prem');
  assert(/recientes/i.test(await page.locator('.pm-sec').first().innerText()), 'sale la sección «Recientes»');
  assert(/Diego Mozo/.test(await page.locator('.pm-pers').first().innerText()), 'Diego es el primero de los recientes');
  assert.strictEqual(await page.locator('.btn-operario', { hasText: 'Diego Mozo' }).count(), 1, 'no aparece dos veces');
  assert(await page.locator('.btn-operario.activo', { hasText: 'Diego Mozo' }).count() === 1, 'y viene elegido de antes');
  await page.keyboard.press('Escape');

  // 6) Tocar una máquina ocupada: quién la tiene y las acciones en fichas
  await cuadro(4).click();
  await page.waitForSelector('.kmodal.prem .pm-quien');
  const menu = (await page.locator('.kmodal').innerText()).replace(/\s+/g, ' ');
  assert(/Lo tiene Beto Operario/i.test(menu) && /1 h 30 min|1 h 3\d min|1 h 29 min/.test(menu), 'enseña quién la tiene y desde cuándo: ' + menu);
  const fichas = (await page.locator('.kmodal .pm-tile').allInnerTexts()).map((x) => x.replace(/\s+/g, ' ').trim());
  assert.strictEqual(fichas.length, 5, 'cinco acciones: ' + fichas.join(' | '));
  assert(/^Dejar/.test(fichas[0]) && await page.locator('.pm-tile.principal').count() === 1, 'Dejar es la acción principal');
  assert(fichas.some((f) => /Pasar a otra persona/.test(f)) && fichas.some((f) => /Cogerlo yo/.test(f)) && fichas.some((f) => /Avisar de un problema/.test(f)) && fichas.some((f) => /Cambiar estado/.test(f)), 'resto de acciones');

  // 7) Dejar: pregunta «¿Quién lo deja?», viene elegido quien la tiene
  await page.locator('.pm-tile.principal').click();
  await page.waitForSelector('.kmodal.prem .pm-pregunta');
  assert(/¿Quién lo deja\?/.test(await page.locator('.pm-pregunta').innerText()), 'pregunta «¿Quién lo deja?»');
  assert(await page.locator('.btn-operario.activo', { hasText: 'Beto Operario' }).count() === 1, 'viene elegido Beto, que la tiene');
  await page.locator('.kmodal .fila-botones .btn:not(.borde)').click();
  await page.waitForFunction(() => !document.querySelector('.kmodal'));
  const dejar = llamadas.filter((x) => x.accion === 'dejar').pop();
  assert(dejar && dejar.args.persona === 'Beto Operario' && dejar.args.dispositivo_id === U(4), 'payload de dejar: ' + JSON.stringify(dejar));
  await quitarCartel();

  // 8) Pasar a otra persona: «¿Quién lo recibe?» y quien la tiene no sale en la lista
  await cuadro(1).click();   // la tiene Diego tras el paso 4
  await page.waitForSelector('.kmodal.prem .pm-quien');
  await page.locator('.pm-tile', { hasText: 'Pasar a otra persona' }).click();
  await page.waitForSelector('.kmodal.prem .pm-pregunta');
  assert(/¿Quién lo recibe\?/.test(await page.locator('.pm-pregunta').innerText()), 'pregunta «¿Quién lo recibe?»');
  assert.strictEqual(await page.locator('.btn-operario', { hasText: 'Diego Mozo' }).count(), 0, 'quien la tiene no puede ser quien la recibe');
  await page.locator('.btn-operario', { hasText: 'Elena Vidal' }).click();
  assert(/Pasar a Elena Vidal/.test(await page.locator('.kmodal .fila-botones .btn:not(.borde)').innerText()), 'el botón dice «Pasar a Elena Vidal»');
  await page.keyboard.press('Escape');

  // 9) Nota obligatoria (avisar): sale desplegada, sin botón «Añadir nota»
  await cuadro(1).click();
  await page.waitForSelector('.kmodal.prem .pm-quien');
  await page.locator('.pm-tile', { hasText: 'Avisar de un problema' }).click();
  await page.waitForSelector('.kmodal.prem .pm-pregunta');
  assert(await page.locator('#notaMov').isVisible(), 'en «Avisar» la nota es obligatoria y se ve');
  assert(!(await page.locator('.pm-addnota').isVisible()), 'y no hay botón «Añadir nota»');
  await page.keyboard.press('Escape');

  // 10) El botón X de la cabecera cierra el menú
  await cuadro(5).click();
  await page.waitForSelector('.kmodal.prem');
  await page.locator('.pm-x').click();
  await page.waitForFunction(() => !document.querySelector('.kmodal'));

  // 11) Vertical (móvil): sin scroll horizontal y con el botón principal siempre a la vista
  await page.setViewportSize({ width: 390, height: 844 });
  await page.waitForTimeout(200);
  assert(await page.evaluate(() => document.documentElement.scrollWidth <= document.documentElement.clientWidth), 'vertical: sin scroll horizontal');
  await cuadro(6).click();
  await page.waitForSelector('.kmodal.prem');
  med = await medidas();
  assert(med.ancho >= 390 - 20 && med.mal.length === 0, 'móvil: ancho completo y nombres enteros: ' + JSON.stringify(med));
  const pie = await page.locator('.pm-pie').boundingBox();
  assert(pie.y + pie.height <= 844, 'el pie con los botones queda dentro de la pantalla: ' + (pie.y + pie.height));
  await page.keyboard.press('Escape');

  // 12) Horizontal bajo (tablet pequeña): el menú cabe y el pie se ve
  await page.setViewportSize({ width: 1024, height: 600 });
  await page.waitForTimeout(200);
  await cuadro(6).click();
  await page.waitForSelector('.kmodal.prem');
  med = await medidas();
  assert(med.mal.length === 0, '1024x600: nombres enteros: ' + med.mal.join(' | '));
  const caja = await page.locator('.kmodal').boundingBox();
  assert(caja.y >= 0 && caja.y + caja.height <= 600, 'el menú cabe en 600 px de alto: ' + JSON.stringify(caja));
  await page.keyboard.press('Escape');

  assert.deepStrictEqual(errores, [], 'sin errores de JavaScript: ' + errores.join(' | '));
  await navegador.close();
  console.log('UI menú premium: TODO OK');
})().catch((e) => { console.error('FALLO:', e.message); process.exit(1); });
