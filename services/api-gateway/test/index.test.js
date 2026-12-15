const { describe, it } = require('node:test');
const assert = require('node:assert/strict');
const http = require('node:http');
const { createApp } = require('../index');

function createJsonStub(routes) {
  return (req, res) => {
    const payload = routes[req.url];
    if (!payload) {
      res.writeHead(404, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ error: 'Not Found' }));
      return;
    }
    res.writeHead(200, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify(payload));
  };
}

async function listenEphemeral(appOrHandler) {
  const server = typeof appOrHandler === 'function' && !appOrHandler.listen
    ? http.createServer(appOrHandler)
    : appOrHandler;
  const httpServer = server.listen
    ? await new Promise((resolve) => {
        const s = server.listen(0, '127.0.0.1', () => resolve(s));
      })
    : server;
  const { port } = httpServer.address();
  return {
    server: httpServer,
    url: `http://127.0.0.1:${port}`,
    close: () => new Promise((resolve) => httpServer.close(resolve))
  };
}

describe('api-gateway', () => {
  it('GET / returns ShopFlow gateway metadata', async () => {
    const { app } = createApp();
    const gw = await listenEphemeral(app);
    try {
      const res = await fetch(`${gw.url}/`);
      assert.equal(res.status, 200);
      const body = await res.json();
      assert.equal(body.application, 'ShopFlow');
      assert.equal(body.service, 'api-gateway');
      assert.equal(body.status, 'running');
    } finally {
      await gw.close();
    }
  });

  it('GET /health returns 200 when ready and 503 when shutting down', async () => {
    const { app, state } = createApp({ initialReady: false });
    const gw = await listenEphemeral(app);
    try {
      const resNotReady = await fetch(`${gw.url}/health`);
      assert.equal(resNotReady.status, 503);

      state.isReady = true;
      const resReady = await fetch(`${gw.url}/health`);
      assert.equal(resReady.status, 200);
      const body = await resReady.json();
      assert.equal(body.status, 'ok');
      assert.equal(body.service, 'api-gateway');

      state.isShuttingDown = true;
      const resShuttingDown = await fetch(`${gw.url}/health`);
      assert.equal(resShuttingDown.status, 503);
    } finally {
      await gw.close();
    }
  });

  it('proxies GET /products and GET /orders to backend services', async () => {
    const productSrv = await listenEphemeral(createJsonStub({
      '/health': { status: 'ok', service: 'product-service' },
      '/products': {
        service: 'product-service',
        count: 1,
        products: [{ id: 'prod-101', name: 'Mechanical Keyboard', price: 89.99, category: 'Electronics' }]
      }
    }));
    const orderSrv = await listenEphemeral(createJsonStub({
      '/health': { status: 'ok', service: 'order-service' },
      '/orders': {
        service: 'order-service',
        count: 1,
        orders: [{ id: 'ord-1001', product: 'Mechanical Keyboard', quantity: 1, status: 'confirmed' }]
      }
    }));
    const { app: gwApp } = createApp({
      productServiceUrl: productSrv.url,
      orderServiceUrl: orderSrv.url
    });
    const gw = await listenEphemeral(gwApp);

    try {
      const readyRes = await fetch(`${gw.url}/health/ready`);
      assert.equal(readyRes.status, 200);
      const readyBody = await readyRes.json();
      assert.equal(readyBody.status, 'ready');

      const prodRes = await fetch(`${gw.url}/products`);
      assert.equal(prodRes.status, 200);
      const prodBody = await prodRes.json();
      assert.equal(prodBody.gateway, 'api-gateway');
      assert.equal(prodBody.service, 'product-service');
      assert.ok(Array.isArray(prodBody.products));
      assert.ok(prodBody.products.length > 0);

      const ordRes = await fetch(`${gw.url}/orders`);
      assert.equal(ordRes.status, 200);
      const ordBody = await ordRes.json();
      assert.equal(ordBody.gateway, 'api-gateway');
      assert.equal(ordBody.service, 'order-service');
      assert.ok(Array.isArray(ordBody.orders));
      assert.ok(ordBody.orders.length > 0);
    } finally {
      await gw.close();
      await productSrv.close();
      await orderSrv.close();
    }
  });

  it('returns 503 when a backend service is unavailable', async () => {
    // Bind an ephemeral server and close it immediately to guarantee an unused port
    const closedSrv = await listenEphemeral((_req, res) => res.end());
    const unusedUrl = closedSrv.url;
    await closedSrv.close();

    const { app: gwApp } = createApp({
      productServiceUrl: unusedUrl,
      orderServiceUrl: unusedUrl,
      requestTimeoutMs: 500
    });
    const gw = await listenEphemeral(gwApp);

    try {
      const prodRes = await fetch(`${gw.url}/products`);
      assert.equal(prodRes.status, 503);
      const prodBody = await prodRes.json();
      assert.equal(prodBody.error, 'Service Unavailable');
      assert.equal(prodBody.dependency, 'product-service');

      const ordRes = await fetch(`${gw.url}/orders`);
      assert.equal(ordRes.status, 503);
      const ordBody = await ordRes.json();
      assert.equal(ordBody.error, 'Service Unavailable');
      assert.equal(ordBody.dependency, 'order-service');

      const readyRes = await fetch(`${gw.url}/health/ready`);
      assert.equal(readyRes.status, 503);
      const readyBody = await readyRes.json();
      assert.equal(readyBody.status, 'degraded');
    } finally {
      await gw.close();
    }
  });

  it('returns 503 when a backend service times out', async () => {
    const slowSrv = await listenEphemeral((_req, _res) => {
      // Intentionally never respond so timeout triggers
    });
    const { app: gwApp } = createApp({
      productServiceUrl: slowSrv.url,
      orderServiceUrl: slowSrv.url,
      requestTimeoutMs: 100
    });
    const gw = await listenEphemeral(gwApp);

    try {
      const res = await fetch(`${gw.url}/products`);
      assert.equal(res.status, 503);
      const body = await res.json();
      assert.equal(body.error, 'Service Unavailable');
      assert.equal(body.dependency, 'product-service');
    } finally {
      await gw.close();
      slowSrv.server.closeAllConnections?.();
      await slowSrv.close();
    }
  });

  it('GET /metrics exposes Prometheus metrics', async () => {
    const { app: gwApp } = createApp();
    const gw = await listenEphemeral(gwApp);
    try {
      await fetch(`${gw.url}/`);
      const res = await fetch(`${gw.url}/metrics`);
      assert.equal(res.status, 200);
      const text = await res.text();
      assert.match(text, /http_requests_total/);
      assert.match(text, /http_request_duration_seconds/);
      assert.match(text, /service_health_status\{service="api-gateway",version="v1"\} 1/);
    } finally {
      await gw.close();
    }
  });

  it('returns 404 JSON for invalid routes', async () => {
    const { app: gwApp } = createApp();
    const gw = await listenEphemeral(gwApp);
    try {
      const res = await fetch(`${gw.url}/non-existent-route`);
      assert.equal(res.status, 404);
      const body = await res.json();
      assert.equal(body.error, 'Not Found');
    } finally {
      await gw.close();
    }
  });
});
