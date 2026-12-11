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

  it('returns 404 JSON for unknown routes', async () => {
    await withTestServer({}, async ({ baseUrl }) => {
      const res = await fetch(`${baseUrl}/does-not-exist`);
      assert.equal(res.status, 404);
      const body = await res.json();
      assert.equal(body.error, 'Not Found');
    });
  });
});
