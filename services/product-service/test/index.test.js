const { describe, it } = require('node:test');
const assert = require('node:assert/strict');
const { createApp, SAMPLE_PRODUCTS } = require('../index');

async function withTestServer(options, fn) {
  const { app, state } = createApp(options);
  const server = await new Promise((resolve) => {
    const s = app.listen(0, '127.0.0.1', () => resolve(s));
  });
  const { port } = server.address();
  const baseUrl = `http://127.0.0.1:${port}`;
  try {
    await fn({ baseUrl, state });
  } finally {
    await new Promise((resolve) => server.close(resolve));
  }
}

describe('product-service', () => {
  it('GET /health returns 200 and healthy status when ready', async () => {
    await withTestServer({}, async ({ baseUrl }) => {
      const res = await fetch(`${baseUrl}/health`);
      assert.equal(res.status, 200);
      const body = await res.json();
      assert.equal(body.status, 'ok');
      assert.equal(body.service, 'product-service');
      assert.equal(body.version, 'v1');
    });
  });

  it('GET /health returns 503 when shutting down or not ready', async () => {
    await withTestServer({ initialReady: false }, async ({ baseUrl, state }) => {
      const resNotReady = await fetch(`${baseUrl}/health`);
      assert.equal(resNotReady.status, 503);

      state.isReady = true;
      state.isShuttingDown = true;
      const resShuttingDown = await fetch(`${baseUrl}/health`);
      assert.equal(resShuttingDown.status, 503);
    });
  });

  it('GET /products returns valid JSON with product id, name, price, and category', async () => {
    await withTestServer({}, async ({ baseUrl }) => {
      const res = await fetch(`${baseUrl}/products`);
      assert.equal(res.status, 200);
      assert.match(res.headers.get('content-type'), /application\/json/);

      const body = await res.json();
      assert.equal(body.service, 'product-service');
      assert.equal(body.count, SAMPLE_PRODUCTS.length);
      assert.ok(Array.isArray(body.products));
      assert.ok(body.products.length > 0);

      for (const product of body.products) {
        assert.equal(typeof product.id, 'string');
        assert.equal(typeof product.name, 'string');
        assert.equal(typeof product.price, 'number');
        assert.equal(typeof product.category, 'string');
      }
    });
  });

  it('GET /metrics exposes Prometheus metrics including request counters and health gauge', async () => {
    await withTestServer({ appVersion: 'v1' }, async ({ baseUrl }) => {
      await fetch(`${baseUrl}/products`);
      const res = await fetch(`${baseUrl}/metrics`);
      assert.equal(res.status, 200);
      const text = await res.text();
      assert.match(text, /http_requests_total/);
      assert.match(text, /http_request_duration_seconds/);
      assert.match(text, /service_health_status\{service="product-service",version="v1"\} 1/);
    });
  });

  it('supports controlled HTTP 500 failure injection mode', async () => {
    await withTestServer(
      { failureMode: 'error', failureRate: 1, appVersion: 'v2-faulty' },
      async ({ baseUrl }) => {
        const healthRes = await fetch(`${baseUrl}/health/live`);
        assert.equal(healthRes.status, 200);

        const res = await fetch(`${baseUrl}/products`);
        assert.equal(res.status, 500);
        const body = await res.json();
        assert.equal(body.error, 'Internal Server Error');
        assert.equal(body.failureMode, 'error');

        const metricsRes = await fetch(`${baseUrl}/metrics`);
        const metricsText = await metricsRes.text();
        assert.match(metricsText, /http_requests_errors_5xx_total.*version="v2-faulty"/);
      }
    );
  });

  it('supports controlled artificial latency mode', async () => {
    await withTestServer(
      { failureMode: 'latency', artificialLatencyMs: 120, appVersion: 'v2-slow' },
      async ({ baseUrl }) => {
        const start = Date.now();
        const res = await fetch(`${baseUrl}/products`);
        const elapsedMs = Date.now() - start;
        assert.equal(res.status, 200);
        assert.ok(elapsedMs >= 100, `Expected delay >= 100ms, got ${elapsedMs}ms`);
      }
    );
  });

  it('supports deterministic intermittent failure mode', async () => {
    const seq = [0.2, 0.8];
    let idx = 0;
    await withTestServer(
      { failureMode: 'intermittent', failureRate: 0.5, randomFn: () => seq[idx++] },
      async ({ baseUrl }) => {
        const first = await fetch(`${baseUrl}/products`);
        assert.equal(first.status, 500);

        const second = await fetch(`${baseUrl}/products`);
        assert.equal(second.status, 200);
      }
    );
  });

  it('returns 404 JSON for unknown routes', async () => {
    await withTestServer({}, async ({ baseUrl }) => {
      const res = await fetch(`${baseUrl}/does-not-exist`);
      assert.equal(res.status, 404);
      const body = await res.json();
      assert.equal(body.error, 'Not Found');
    });
  });
});
