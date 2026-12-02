// Prueba de la web (Chromium sin cabeza, con Playwright) del «uso sin registro» de 010 + 011: pulsación larga → «Lo está usando alguien sin
// registrarse» (el jefe elige QUIÉN es y queda a su nombre; o «No sé quién es» y queda como «Sin registrar»), cómo queda el cuadro, el menú de un cuadro «Sin registrar» (dejar / asignar / cogerlo yo), el aviso en «Ahora» y el bloque
// de estadísticas. La función de borde se simula (sin Supabase): se comprueba la pantalla y lo que manda al servidor.
// Uso: node dispositivos/pruebas/ui_sin_registro.js      (CAPTURAS=<carpeta> guarda capturas)
const { chromium } = require('playwright');
const path = require('path');
const fs = require('fs');
const assert = require('assert');

const API = 'https://dbxlrnupiwemnarlxmcv.supabase.co/functions/v1/dispositivos';
const U = (n) => '00000000-0000-4000-8000-00000000000' + n;
const CAP = process.env.CAPTURAS || '';
if (CAP) fs.mkdirSync(CAP, { recursive: true });

function estadoInicial() {
  const base = { activo: true, tiene: null, desde: null, fuera: false, fuera_motivo: null, fuera_desde: null, estado: 'operativo', estado_nota: null, estado_desde: null, enlazado: true, pendiente_cs: false };
  const hace = (min) => new Date(Date.now() - min * 60000).toISOString();
  return {
    ok: true, ahora: new Date().toISOString(), con_pin: false,
    dispositivos: [
      Object.assign({}, base, { id: U(1), nombre: '#1 Carretilla Linde', grupo: 'Máquina', serie: 'AAA' }),
      Object.assign({}, base, { id: U(2), nombre: '#2 Apilador Still', grupo: 'Máquina', serie: 'BBB', tiene: 'Beto Operario', desde: hace(50) }),
      Object.assign({}, base, { id: U(3), nombre: '#3 Retráctil Linde', grupo: 'Máquina', serie: 'CCC' }),
      Object.assign({}, base, { id: U(4), nombre: '#5 Transpaleta Still', grupo: 'Máquina', serie: 'ZY1' })
    ],
    personas: [{ id: 'p1', nombre: 'Ana Jefa', grupo: 'Jefe', activo: true }, { id: 'p2', nombre: 'Beto Operario', grupo: 'Operario', activo: true }, { id: 'p3', nombre: 'Carla Operaria', grupo: 'Operario', activo: true }],
    avisos: [], sin_registro: [], sin_registro_pend: 0
  };
}

(async () => {
  const navegador = await chromium.launch();
  const ctx = await navegador.newContext({ viewport: { width: 420, height: 900 }, hasTouch: false, deviceScaleFactor: CAP ? 2 : 1 });
  const page = await ctx.newPage();
  const errores = [];
  global.__page = page;
  page.on('pageerror', (e) => errores.push(e.message));
  page.on('console', (m) => { if (m.type() === 'error' && !/Failed to load resource|net::ERR/.test(m.text())) errores.push(m.text()); });
  let est = estadoInicial();
  const llamadas = [];
  let rechazo = null;                       // si se pone, la próxima uso_sin_registro devuelve este rechazo
  const idDe = (a) => est.dispositivos.find((x) => x.id === a.dispositivo_id);
  await page.route(API, async (route) => {
    const cuerpo = JSON.parse(route.request().postData());
    llamadas.push(cuerpo);
    const a = cuerpo.args || {};
    let res = { ok: true };
    if (cuerpo.accion === 'estado') res = est;
    else if (cuerpo.accion === 'uso_sin_registro') {
      if (rechazo) { res = Object.assign({}, est, rechazo); rechazo = null; }
      else if (a.usuario) {
        const d = idDe(a);                                  // identificado: queda a nombre de la persona, sin caso abierto
        d.tiene = a.usuario; d.desde = new Date().toISOString();
        est.sin_registro_pend++;
        res = est;
      } else {
        const d = idDe(a);
        const antes = d.tiene;
        d.tiene = 'Sin registrar'; d.desde = new Date().toISOString();
        est.sin_registro = est.sin_registro.filter((c) => c.dispositivo_id !== d.id).concat([{ id: est.sin_registro.length + 1, dispositivo_id: d.id, por: a.persona, cree: a.cree || null, nota: a.nota || null, antes: antes || null, ts: d.desde }]);
        est.sin_registro_pend++;
        res = est;
      }
    } else if (cuerpo.accion === 'dejar' || cuerpo.accion === 'pasar' || cuerpo.accion === 'coger') {
      const d = idDe(a);
      d.tiene = cuerpo.accion === 'dejar' ? null : (a.para || a.persona);
      d.desde = d.tiene ? new Date().toISOString() : null;
      est.sin_registro = est.sin_registro.filter((c) => c.dispositivo_id !== d.id);
      res = est;
    } else if (cuerpo.accion === 'estadisticas') {
      res = { ok: true, dias: 30, desde: new Date(Date.now() - 29 * 86400000).toISOString(),
        resumen: { usos: 5, minutos: 300, media_min: 60, olvidos: 0, traspasos: 1, en_uso_ahora: 1, fuera_ahora: 0, paradas: 0 },
        personas: [{ persona: 'Beto Operario', usos: 3, minutos: 200, olvidos: 0 }], dispositivos: [{ id: U(1), nombre: '#1 Carretilla Linde', grupo: 'Máquina', usos: 3, minutos: 200, olvidos: 0, ultimo: new Date().toISOString(), dias_sin_uso: 0 }],
        olvidos: [], por_hora: new Array(24).fill(0).map((_, i) => (i === 9 ? 3 : 0)),
        sin_registro: { total: 4, abiertos: 1, pendientes_aviso: 0, identificados: 2, sin_identificar: 1, por_persona: [{ persona: 'Carla Operaria', veces: 2 }, { persona: 'Beto Operario', veces: 1 }],
          por_dispositivo: [{ dispositivo: '#1 Carretilla Linde', veces: 2 }, { dispositivo: 'PDA Recepción 1', veces: 1 }],
          casos: [
            { id: 4, ts: new Date().toISOString(), dispositivo: '#3 Retráctil Linde', por: 'Ana Jefa', usuario: 'Carla Operaria', cree: null, nota: 'Sin PDA', antes: null, abierto: false, cierre: 'identificado', cierre_a: 'Carla Operaria', cierre_por: 'Ana Jefa', minutos: 0 },
            { id: 3, ts: new Date().toISOString(), dispositivo: '#1 Carretilla Linde', por: 'Ana Jefa', cree: 'Un chico de la contrata', nota: 'Sin chaleco', antes: null, abierto: true, minutos: 25 },
            { id: 2, ts: new Date(Date.now() - 86400000).toISOString(), dispositivo: 'PDA Recepción 1', por: 'Beto Operario', cree: null, nota: null, antes: 'Carla Operaria', abierto: false, cierre: 'asignado', cierre_a: 'Dani', cierre_por: 'Ana Jefa', minutos: 40 },
            { id: 1, ts: new Date(Date.now() - 2 * 86400000).toISOString(), dispositivo: '#1 Carretilla Linde', por: 'Carla Operaria', cree: 'Dani', nota: null, antes: null, abierto: false, cierre: 'devuelto', cierre_por: 'Carla Operaria', minutos: 90 }
          ] } };
    }
    await route.fulfill({ status: 200, contentType: 'application/json', body: JSON.stringify(res) });
  });
  await page.addInitScript(() => { try { localStorage.setItem('rd_clave', 'clave-de-prueba'); localStorage.setItem('rd_cierre', 'x'); } catch (e) {} });
  await page.goto('file://' + path.resolve(__dirname, '../index.html'));
  await page.waitForSelector('.cuadro');

  const cuadro = (n) => page.locator('.cuadro', { hasText: n });
  const texto = async (loc) => (await loc.innerText()).replace(/\s+/g, ' ');
  const sinCartel = () => page.waitForSelector('.cartel', { state: 'detached', timeout: 15000 }).catch(() => {});     // el aviso de «revisa el agua» tapa la pantalla unos segundos
  const largo = async (loc) => {
    await sinCartel();
    await loc.evaluate((el) => el.scrollIntoView({ block: 'start' }));       // lejos del toast que sale abajo
    const b = await loc.boundingBox();
    await page.mouse.move(b.x + b.width / 2, b.y + b.height / 2);
    await page.mouse.down();
    await page.waitForTimeout(800);
    await page.mouse.up();
  };
  const captura = async (nombre) => { if (CAP) await page.screenshot({ path: path.join(CAP, nombre + '.png') }); };
  const cierraModal = async () => { if (await page.locator('.kmodal').count()) { await page.keyboard.press('Escape'); await page.waitForTimeout(250); } };
  const elegir = async (nombre) => { await page.locator('.btn-operario.pers', { hasText: nombre }).click(); };
  const primario = () => page.locator('.pm-pie .btn:not(.borde), .kmodal .fila-botones .btn:not(.borde)').first();

  // 1) La pulsación larga ofrece el aviso de uso sin registro, aparte de los estados
  await largo(cuadro('#1'));
  await page.waitForSelector('.kmodal .lista-estados');
  const sr = page.locator('.kmodal .op-estado.sr');
  assert.strictEqual(await sr.count(), 1, 'en el menú de estado hay una opción de uso sin registrar');
  assert(/alguien sin registrarse/.test(await texto(sr)), 'la opción lo dice: ' + await texto(sr));
  assert.strictEqual(await page.locator('.kmodal .op-estado:not(.sr)').count(), 4, 'los 4 estados de una máquina siguen ahí');
  await captura('1-pulsacion-larga-menu');

  // 2) El jefe elige QUIÉN es o «No sé quién es»; aquí, sin identificar: «cree que es» + nota → manda uso_sin_registro con lo esperado
  await sr.click();
  await page.waitForSelector('.pm-pregunta');
  assert(/¿Quién lo está usando sin haberse registrado\?/.test(await page.locator('.pm-pregunta').first().innerText()), 'pregunta quién lo usa sin haberse registrado');
  assert.strictEqual(await page.locator('#quienMov').count(), 1, 'hay lista «Lo anota (jefe de equipo)»');
  assert.strictEqual(await page.locator('#quienMov').inputValue(), '', 'nada elegido por defecto (aparato compartido)');
  assert.strictEqual(await page.locator('#quienMov optgroup').count(), 2, 'agrupada: jefes y operarios');
  assert.strictEqual(await page.locator('.pm-desc').count(), 1, 'hay opción «No sé quién es»');
  assert(!(await page.locator('#extraMov').isVisible()), 'el campo «quién crees que es» solo sale con «No sé quién es»');
  assert.strictEqual(await page.locator('.pm-extra').count(), 0, 'sin la fila de «otras opciones» (aquí sobra)');
  assert(await primario().isDisabled(), 'sin elegir a nadie no se puede enviar');
  await captura('2-formulario');
  await elegir('Carla');
  assert(/Registrar a Carla Operaria y avisar/.test(await texto(primario())), 'botón con la persona: ' + await texto(primario()));
  assert(!(await page.locator('#extraMov').isVisible()), 'con una persona elegida no hace falta «cree que es»');
  await page.locator('.pm-desc').click();
  assert(await page.locator('.pm-desc').getAttribute('aria-pressed') === 'true' && !(await primario().isDisabled()), '«No sé quién es» se puede enviar');
  assert(/Anotar sin identificar y avisar/.test(await texto(primario())), 'botón: ' + await texto(primario()));
  assert.strictEqual(await page.locator('.btn-operario.pers.activo:not(.pm-desc)').count(), 0, 'y desmarca a la persona');
  assert(await page.locator('#extraMov').isVisible(), 'ahora sí sale «quién crees que es»');
  await captura('2b-no-se-quien-es');
  await primario().click();
  await page.waitForSelector('.error-modal');
  assert(/Elige quién lo anota/.test(await page.locator('.error-modal').innerText()), 'sin jefe que lo anote no se envía');
  assert(!llamadas.some((l) => l.accion === 'uso_sin_registro'), 'y no se ha llamado al servidor');
  await page.locator('#quienMov').selectOption('Beto Operario');
  await page.fill('#extraMov', '  Un chico de la contrata ');
  await page.locator('.pm-addnota').click();
  await page.fill('#notaMov', 'Sin chaleco ni PDA');
  await primario().click();
  await page.waitForSelector('.cuadro.sinreg');
  const env = llamadas.filter((l) => l.accion === 'uso_sin_registro').pop();
  assert.deepStrictEqual(env.args, { dispositivo_id: U(1), persona: 'Beto Operario', usuario: '', cree: 'Un chico de la contrata', nota: 'Sin chaleco ni PDA', tiene: '' }, 'lo que manda al servidor: ' + JSON.stringify(env.args));

  // 3) Cómo queda: cuadro distinto, banner en «Ahora», aviso de confirmación
  const c1 = cuadro('#1');
  assert(/SIN REGISTRAR/.test(await texto(c1)), 'el cuadro dice SIN REGISTRAR: ' + await texto(c1));
  assert(/\bdesde\b/.test(await texto(c1)), 'y desde cuándo');
  assert((await c1.getAttribute('aria-label')).includes('sin registrar'), 'etiqueta accesible');
  const banner = page.locator('.aviso-modal.mal');
  assert.strictEqual(await banner.count(), 1, 'banner de uso sin registrar en «Ahora»');
  assert(/1 en uso sin registrar: #1/.test(await texto(banner)), 'el banner nombra el dispositivo: ' + await texto(banner));
  assert(/sin identificar/.test(await page.locator('.toasts').innerText()), 'toast de confirmación');
  await captura('3-cuadro-sin-registrar');

  // 4) Tocar el cuadro: menú propio con quién avisó y qué se sabe
  await sinCartel();
  await c1.click();
  await page.waitForSelector('.pm-quien.sinreg');
  const quien = await texto(page.locator('.pm-quien.sinreg'));
  assert(/Alguien sin registrar/.test(quien) && /Lo anotó Beto Operario/.test(quien) && /Cree que es: Un chico de la contrata/.test(quien) && /Sin chaleco ni PDA/.test(quien), 'el menú cuenta el caso: ' + quien);
  const tiles = await texto(page.locator('.pm-acc'));
  assert(/Dejar/.test(tiles) && /Asignarlo a quien lo usa/.test(tiles) && /Cogerlo yo/.test(tiles) && !/Pasar a otra persona/.test(tiles), 'acciones adaptadas: ' + tiles);
  await captura('4-menu-cuadro-sin-registrar');

  // 5) Asignarlo a quien lo usa → pasar con la persona elegida; el caso desaparece de los abiertos
  await page.locator('.pm-tile', { hasText: 'Asignarlo a quien lo usa' }).click();
  await page.waitForSelector('.pm-pregunta');
  assert(/¿Quién lo está usando\?/.test(await page.locator('.pm-pregunta').first().innerText()), 'pregunta quién lo usa');
  await elegir('Carla');
  await primario().click();
  await page.waitForFunction(() => !document.querySelector('.cuadro.sinreg'));
  const pas = llamadas.filter((l) => l.accion === 'pasar').pop();
  assert.deepStrictEqual([pas.args.persona, pas.args.para, pas.args.de], ['Carla Operaria', 'Carla Operaria', 'Sin registrar'], 'pasar de «Sin registrar» a Carla: ' + JSON.stringify(pas.args));
  assert(/Carla/.test(await texto(cuadro('#1'))), 'ahora lo tiene Carla');
  assert.strictEqual(await page.locator('.aviso-modal.mal').count(), 0, 'sin banner cuando ya no hay ninguno');

  // 6) Sobre algo que ya figuraba cogido: avisa de lo que se anota y manda `tiene`
  await largo(cuadro('#2'));
  await page.waitForSelector('.kmodal .op-estado.sr');
  await page.locator('.kmodal .op-estado.sr').click();
  await page.waitForSelector('.pm-pregunta');
  const aviso = await page.locator('.kmodal .aviso-modal').first().innerText();
  assert(/figura que lo tiene Beto Operario/.test(aviso) && /lo deja/.test(aviso), 'avisa de quién figuraba: ' + aviso);
  assert.strictEqual(await page.locator('.btn-operario.pers', { hasText: 'Beto' }).count(), 0, 'quien figura con él no sale entre las personas (ya está registrado)');
  assert.strictEqual(await page.locator('#quienMov').inputValue(), 'Beto Operario', 'quien lo anotó antes queda preseleccionado en este aparato');
  await page.locator('.pm-desc').click();
  await page.locator('#quienMov').selectOption('Ana Jefa');
  await primario().click();
  await page.waitForSelector('.cuadro.sinreg');
  const env2 = llamadas.filter((l) => l.accion === 'uso_sin_registro').pop();
  assert.deepStrictEqual([env2.args.persona, env2.args.usuario, env2.args.tiene, env2.args.cree, env2.args.nota], ['Ana Jefa', '', 'Beto Operario', '', ''], 'manda quién figuraba y no inventa texto: ' + JSON.stringify(env2.args));

  // 7) Dejarlo: «Sin registrar» no está en la lista, hay que elegir quién registra que queda libre
  await sinCartel();
  await cuadro('#2').click();
  await page.waitForSelector('.pm-quien.sinreg');
  await page.locator('.pm-tile.principal').click();
  await page.waitForSelector('.pm-pregunta');
  assert(/Lo usaba alguien sin registrar/.test(await page.locator('.kmodal .aviso-modal').first().innerText()), 'el aviso de dejar lo explica');
  assert(await primario().isDisabled(), 'sin elegir quién, no se puede dejar');
  await elegir('Ana');
  assert(/Dejar \(lo registra Ana Jefa\)/.test(await texto(primario())), 'botón: ' + await texto(primario()));
  await primario().click();
  await page.waitForFunction(() => !document.querySelector('.cuadro.sinreg'));
  const dej = llamadas.filter((l) => l.accion === 'dejar').pop();
  assert.deepStrictEqual([dej.args.persona, dej.args.tiene], ['Ana Jefa', 'Sin registrar'], 'dejar manda quién lo registra y quién lo tenía: ' + JSON.stringify(dej.args));
  assert(/LIBRE/.test(await texto(cuadro('#2'))), 'queda libre');

  // 7b) Identificado: el jefe elige a la persona → queda a su nombre, sin caso abierto ni «Sin registrar»
  await sinCartel();
  await largo(cuadro('#5'));
  await page.waitForSelector('.kmodal .op-estado.sr');
  await page.locator('.kmodal .op-estado.sr').click();
  await page.waitForSelector('.pm-pregunta');
  assert(/Ahora figura libre/.test(await page.locator('.kmodal .aviso-modal').first().innerText()), 'avisa de que está libre');
  assert.strictEqual(await page.locator('#quienMov').inputValue(), 'Ana Jefa', 'el jefe que anotó antes sale preseleccionado');
  await elegir('Carla');
  await page.locator('#quienMov').selectOption('Beto Operario');
  await primario().click();
  await page.waitForFunction(() => /Carla/.test((Array.from(document.querySelectorAll('.cuadro')).find((x) => /#5/.test(x.innerText)) || {}).innerText || ''));
  const env3 = llamadas.filter((l) => l.accion === 'uso_sin_registro').pop();
  assert.deepStrictEqual(env3.args, { dispositivo_id: U(4), persona: 'Beto Operario', usuario: 'Carla Operaria', cree: '', nota: '', tiene: '' }, 'manda quién lo anota y quién lo usa: ' + JSON.stringify(env3.args));
  assert(!/SIN REGISTRAR/.test(await texto(cuadro('#5'))), 'el cuadro queda a nombre de Carla, no «Sin registrar»');
  assert(/queda a nombre de Carla Operaria/.test(await page.locator('.toasts').innerText()), 'toast: queda a nombre de Carla');

  // 8) Pantalla desfasada: el servidor dice que ahora lo tiene otra persona → se muestra el motivo y la pantalla se refresca
  await largo(cuadro('#3'));
  await page.waitForSelector('.kmodal .op-estado.sr');
  await page.locator('.kmodal .op-estado.sr').click();
  await page.waitForSelector('.pm-pregunta');
  await page.locator('.pm-desc').click();
  await page.locator('#quienMov').selectOption('Ana Jefa');
  est.dispositivos.find((x) => x.id === U(3)).tiene = 'Carla Operaria'; est.dispositivos.find((x) => x.id === U(3)).desde = new Date().toISOString();
  rechazo = { ok: false, codigo: 'cambio', error: 'Ahora lo tiene Carla Operaria: la pantalla estaba desfasada. Vuelve a intentarlo.', tiene: 'Carla Operaria' };
  await primario().click();
  await page.waitForSelector('.error-modal');
  assert(/Ahora lo tiene Carla Operaria/.test(await page.locator('.error-modal').innerText()), 'se ve el motivo del rechazo');
  assert(/Carla/.test(await texto(cuadro('#3'))), 'y el cuadro ya refleja quién lo tiene');
  await cierraModal();

  // 9) Estadísticas: el bloque nuevo
  await page.locator('button[role="tab"]', { hasText: /Historial|Datos/ }).first().click().catch(() => {});
  await page.evaluate(() => { var b = Array.prototype.filter.call(document.querySelectorAll('button'), function (x) { return /Estad/.test(x.textContent); })[0]; if (b) b.click(); });
  await page.waitForSelector('.est-grid', { timeout: 5000 });
  const grid = await texto(page.locator('.est-grid'));
  assert(/Sin registrar\s*4/i.test(grid) && /1 sin identificar en uso/.test(grid), 'tarjeta de resumen: ' + grid);
  const cuerpo = await texto(page.locator('#estLista'));
  assert(/Usos sin registro 4/i.test(cuerpo), 'sección de usos sin registro');
  assert(/Quién no se registró/i.test(cuerpo) && /Carla Operaria.*2 veces/.test(cuerpo) && /Beto Operario.*1 vez/.test(cuerpo), 'ranking por persona');
  assert(/Carla Operaria · #3 Retráctil Linde/.test(cuerpo) && /quedó a nombre de Carla Operaria/.test(cuerpo) && /Lo anotó Ana Jefa/.test(cuerpo), 'caso identificado: quién y cómo quedó');
  assert(/sin identificar/.test(cuerpo), 'el caso sin identificar se distingue');
  assert(/Un chico de la contrata/.test(cuerpo) && /sigue en uso sin registrar/i.test(cuerpo), 'caso abierto con quién cree que es');
  assert(/asignado a Dani \(Ana Jefa\)/.test(cuerpo) && /devuelto \(Carla Operaria\)/.test(cuerpo) && /figuraba Carla Operaria/.test(cuerpo), 'casos cerrados con cómo acabaron');
  assert(/#1 Carretilla Linde.*2 veces/.test(cuerpo), 'ranking por dispositivo');
  await captura('5-estadisticas');

  assert.deepStrictEqual(errores, [], 'sin errores en la consola: ' + errores.join(' | '));
  await navegador.close();
  console.log('OK ui_sin_registro');
})().catch(async (e) => {
  console.error(e);
  if (process.env.DEPURAR && global.__page) await global.__page.screenshot({ path: process.env.DEPURAR }).catch(() => {});
  process.exit(1);
});
