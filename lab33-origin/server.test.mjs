import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createApp, startApp } from './server.mjs';

const app = createApp();
await new Promise(resolve => app.listen(0, '127.0.0.1', resolve));
const base = `http://127.0.0.1:${app.address().port}`;

test('API waits, does not cache, and returns a fresh response for each request', async () => {
  try {
    const started = performance.now();
    const first = await fetch(base + '/api/time');
    const a = await first.json();
    assert.equal(first.status, 200);
    assert.ok(performance.now() - started >= 900, 'the processing delay must actually occur');
    assert.equal(first.headers.get('cache-control'), 'no-store');
    assert.match(first.headers.get('server-timing'), /^app;dur=/);
    assert.equal(a.delay_ms, 1000);
    assert.ok(a.processing_ms >= 900);
    const second = await fetch(base + '/api/time');
    const b = await second.json();
    assert.notEqual(a.request_id, b.request_id);
    assert.notEqual(a.current_time, b.current_time);

    const health = await fetch(base + '/healthz');
    assert.deepEqual(await health.json(), { status: 'ok' });
    const home = await fetch(base + '/');
    assert.equal(home.status, 200);
    assert.match(home.headers.get('cache-control'), /public, max-age=300/);
    const cached = await fetch(base + '/', { headers: { 'If-None-Match': home.headers.get('etag') } });
    assert.equal(cached.status, 304);
    assert.equal((await fetch(base + '/missing')).status, 404);
    assert.equal((await fetch(base + '/api/time', { method: 'POST' })).status, 405);
  } finally {
    await new Promise(resolve => app.close(resolve));
  }
});

test('VPS startup binds to loopback when requested', async () => {
  const server = startApp({ host: '127.0.0.1', port: 0 });
  try {
    await new Promise((resolve, reject) => {
      server.once('listening', resolve);
      server.once('error', reject);
    });
    const address = server.address();
    assert.equal(address.address, '127.0.0.1');
    const health = await fetch(`http://127.0.0.1:${address.port}/healthz`);
    assert.equal(health.status, 200);
  } finally {
    await new Promise(resolve => server.close(resolve));
  }
});
