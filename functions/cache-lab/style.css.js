const TTL_SECONDS = 60;
const RUN_ID = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/;
const NO_STORE = { 'Cache-Control': 'no-store' };

function runKey(request) {
  const url = new URL(request.url);
  const run = url.searchParams.get('run');
  if (!run || !RUN_ID.test(run)) return null;
  url.search = '';
  url.searchParams.set('run', run);
  return new Request(url);
}

function cssResponse(css, metadata, result) {
  const headers = new Headers(metadata);
  // The Cache API copy has its own TTL. The browser always requests a fresh measurement.
  headers.set('Cache-Control', 'no-store');
  headers.set('X-Lab-Cache', result);
  return new Response(css, { headers });
}

export async function onRequestGet({ request, env }) {
  const url = new URL(request.url);
  const version = url.searchParams.get('version');
  const originOnly = url.searchParams.get('source') === 'origin';
  const key = runKey(request);
  if (!key || (version !== '1' && version !== '2')) {
    return new Response('Expected run UUID and version 1 or 2.', { status: 400, headers: NO_STORE });
  }

  const cache = caches.default;
  if (!originOnly) {
    const cached = await cache.match(key);
    if (cached) return cssResponse(cached.body, cached.headers, 'HIT');
  }

  const asset = await env.ASSETS.fetch(new URL(`/cache-lab/archive/v${version}.css`, url));
  if (!asset.ok) return new Response('CSS archive unavailable.', { status: 502, headers: NO_STORE });
  const headers = new Headers({
    'Content-Type': 'text/css; charset=utf-8',
    'Cache-Control': `public, max-age=${TTL_SECONDS}`,
    'X-Lab-Version': version,
    'X-Lab-TTL': String(TTL_SECONDS),
    'X-Lab-Expires-At': String(Date.now() + TTL_SECONDS * 1000),
  });
  const css = await asset.text();
  if (!originOnly) await cache.put(key, new Response(css, { headers }));
  return cssResponse(css, headers, originOnly ? 'BYPASS' : 'MISS');
}

export async function onRequestPost({ request }) {
  const url = new URL(request.url);
  const key = runKey(request);
  if (!key || url.searchParams.get('action') !== 'purge') {
    return new Response('Expected run UUID and purge action.', { status: 400, headers: NO_STORE });
  }
  const deleted = await caches.default.delete(key);
  return Response.json({ deleted }, { headers: NO_STORE });
}
