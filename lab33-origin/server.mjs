import { createServer } from 'node:http';
import { randomUUID, createHash } from 'node:crypto';
import { setTimeout as delay } from 'node:timers/promises';
import { performance } from 'node:perf_hooks';
import { fileURLToPath } from 'node:url';
import { resolve } from 'node:path';

const html = Buffer.from(`<!doctype html>
<html lang="ru"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Лабораторная 3.3 — сервер API</title>
<style>body{max-width:760px;margin:64px auto;padding:0 24px;font:18px/1.6 system-ui;color:#19342b;background:#f8faf6}a{color:#17694e}code{background:#e8f0e9;padding:3px 6px}</style>
<h1>Лабораторная 3.3</h1><p>Сервер API работает.</p>
<p><a href="/api/time">Получить время с задержкой в одну секунду</a></p>
<p>Каждый ответ <code>/api/time</code> содержит новое время и идентификатор. Заголовок <code>Cache-Control: no-store</code> запрещает его сохранение в кэше.</p>
<p>Главная страница статическая и разрешает кэширование на 5 минут.</p></html>`);
const etag = '"' + createHash('sha256').update(html).digest('hex') + '"';

function sendJson(res, status, value, headers = {}, head = false) {
  const body = Buffer.from(JSON.stringify(value));
  res.writeHead(status, {
    'Content-Type': 'application/json; charset=utf-8',
    'Cache-Control': 'no-store',
    'Access-Control-Allow-Origin': '*',
    'X-Content-Type-Options': 'nosniff',
    'Content-Length': body.length,
    ...headers,
  });
  res.end(head ? undefined : body);
}

export function createApp() {
  return createServer(async (req, res) => {
    try {
      if (!['GET', 'HEAD'].includes(req.method)) {
        return sendJson(res, 405, { error: 'Method not allowed' }, { Allow: 'GET, HEAD' });
      }
      const head = req.method === 'HEAD';
      const { pathname } = new URL(req.url, 'http://localhost');
      if (pathname === '/healthz') return sendJson(res, 200, { status: 'ok' }, {}, head);
      if (pathname === '/') {
        const headers = {
          'Content-Type': 'text/html; charset=utf-8',
          'Cache-Control': 'public, max-age=300',
          'X-Content-Type-Options': 'nosniff',
          ETag: etag,
        };
        if (req.headers['if-none-match'] === etag) {
          res.writeHead(304, headers);
          return res.end();
        }
        res.writeHead(200, { ...headers, 'Content-Length': html.length });
        return res.end(head ? undefined : html);
      }
      if (pathname === '/api/time') {
        const started = performance.now();
        await delay(1000);
        if (res.destroyed) return;
        const processingMs = Number((performance.now() - started).toFixed(2));
        return sendJson(res, 200, {
          current_time: new Date().toISOString(),
          request_id: randomUUID(),
          delay_ms: 1000,
          processing_ms: processingMs,
          message: 'Динамический ответ сервера API. Этот ответ не должен кэшироваться.',
        }, { 'Server-Timing': `app;dur=${processingMs}`, 'X-Lab-Delay-Ms': '1000' }, head);
      }
      return sendJson(res, 404, { error: 'Not found' }, {}, head);
    } catch (error) {
      if (!res.headersSent && !res.destroyed) sendJson(res, 500, { error: 'Internal server error' });
      else res.destroy();
      console.error(error.message);
    }
  });
}

export function startApp({ host = process.env.HOST || '0.0.0.0', port = Number(process.env.PORT || 3000) } = {}) {
  const server = createApp();
  server.listen(port, host, () => console.log(`Lab 3.3 API listening on ${host}:${server.address().port}`));
  return server;
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  startApp();
}
