const buttons = [...document.querySelectorAll('button')];
const results = document.querySelector('#results');
const status = document.querySelector('#status');
const preview = document.querySelector('#preview');
const remaining = document.querySelector('#remaining');
const appliedCss = document.createElement('style');
document.head.append(appliedCss);

let run;
let sourceVersion;
let expiresAt;

function renderServerVersion() {
  const color = sourceVersion === '1' ? 'голубой' : 'розовый';
  status.textContent = `CSS на сервере в этом опыте: v${sourceVersion} (${color}).`;
}

function reset() {
  run = crypto.randomUUID();
  sourceVersion = '1';
  expiresAt = 0;
  results.replaceChildren();
  appliedCss.textContent = '';
  preview.textContent = 'Цвет CSS появится после запроса.';
  renderServerVersion();
  renderRemaining();
}

function renderRemaining() {
  const seconds = Math.max(0, Math.ceil((expiresAt - Date.now()) / 1000));
  remaining.textContent = expiresAt ? (seconds ? `Копия в кэше действует ещё ${seconds} с.` : 'Срок хранения копии истёк. Нажми «Загрузить CSS».') : '';
}

function endpoint(params) {
  const url = new URL('style.css', location.href);
  url.search = new URLSearchParams({ run, ...params });
  return url;
}

function log(action, result, version, ray) {
  const row = results.insertRow(0);
  const dataCenter = ray?.match(/-([A-Z]{3})$/)?.[1] || '—';
  for (const value of [new Date().toLocaleTimeString('ru-RU'), action, result, version, dataCenter]) {
    row.insertCell().textContent = value;
  }
}

async function getCss(originOnly = false) {
  const params = { version: sourceVersion };
  if (originOnly) params.source = 'origin';
  const response = await fetch(endpoint(params), { cache: 'no-store' });
  const version = response.headers.get('X-Lab-Version');
  const result = response.headers.get('X-Lab-Cache');
  if (!response.ok || !version || !result) {
    throw new Error('CSS-эксперимент доступен на Cloudflare Pages после развёртывания функции.');
  }
  const css = await response.text();
  log(originOnly ? 'Проверили CSS на сервере' : 'Загрузили CSS', result, `v${version}`, response.headers.get('CF-Ray'));
  if (!originOnly) {
    appliedCss.textContent = css;
    preview.textContent = `Получен CSS v${version} · ${result}`;
    expiresAt = Number(response.headers.get('X-Lab-Expires-At'));
    renderRemaining();
  }
}

async function purge() {
  const response = await fetch(endpoint({ action: 'purge' }), { method: 'POST' });
  if (!response.ok || !response.headers.get('Content-Type')?.includes('application/json')) {
    throw new Error('Cloudflare не подтвердил очистку. Проверь адрес страницы.');
  }
  const { deleted } = await response.json();
  log('Очистили кэш', deleted ? 'Копия удалена' : 'Копии уже нет', '—', response.headers.get('CF-Ray'));
  await getCss();
}

function action(id, handler) {
  document.querySelector(id).addEventListener('click', async () => {
    buttons.forEach(button => { button.disabled = true; });
    try {
      await handler();
      renderServerVersion();
    } catch (error) {
      status.textContent = error.message;
    } finally {
      buttons.forEach(button => { button.disabled = false; });
    }
  });
}

action('#load', () => getCss());
action('#switch', async () => { sourceVersion = '2'; await getCss(true); });
action('#purge', purge);
action('#reset', reset);
reset();
setInterval(renderRemaining, 1000);
