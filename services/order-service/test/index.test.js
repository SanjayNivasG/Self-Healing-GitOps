const { describe, it } = require('node:test');
const assert = require('node:assert/strict');
const { createApp, SAMPLE_ORDERS } = require('../index');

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

describe('order-service', () => {
  it('GET /health returns 200 and healthy status when ready', async () => {
    await withTestServer({}, async ({ baseUrl }) => {
      const res = await fetch(`${baseUrl}/health`);
      assert.equal(res.status, 200);
      const body = await res.json();
      assert.equal(body.status, 'ok');
      assert.equal(body.service, 'order-service');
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

  it('GET /orders returns valid JSON with order id, product, quantity, and status', async () => {
    await withTestServer({}, async ({ baseUrl }) => {
      const res = await fetch(`${baseUrl}/orders`);
      assert.equal(res.status, 200);
      assert.match(res.headers.get('content-type'), /application\/json/);

      const body = await res.json();
      assert.equal(body.service, 'order-service');
      assert.equal(body.count, SAMPLE_ORDERS.length);
      assert.ok(Array.isArray(body.orders));
      assert.ok(body.orders.length > 0);

      for (const order of body.orders) {
        assert.equal(typeof order.id, 'string');
        assert.equal(typeof order.product, 'string');
        assert.equal(typeof order.quantity, 'number');
        assert.equal(typeof order.status, 'string');
      }
    });
  });

  it('GET /metrics exposes Prometheus metrics', async () => {
    await withTestServer({}, async ({ baseUrl }) => {
      await fetch(`${baseUrl}/orders`);
      const res = await fetch(`${baseUrl}/metrics`);
      assert.equal(res.status, 200);
      const text = await res.text();
      assert.match(text, /http_requests_total/);
      assert.match(text, /http_request_duration_seconds/);
      assert.match(text, /service_health_status\{service="order-service",version="v1"\} 1/);
    });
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
