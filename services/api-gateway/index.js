const express = require('express');
const client = require('prom-client');

const SERVICE_NAME = 'api-gateway';
const DEFAULT_PORT = 3000;
const DEFAULT_HOST = '0.0.0.0';
const DEFAULT_PRODUCT_SERVICE_URL = 'http://product-service:3001';
const DEFAULT_ORDER_SERVICE_URL = 'http://order-service:3002';
const DEFAULT_REQUEST_TIMEOUT_MS = 3000;

function log(level, message, meta = {}) {
  const entry = {
    timestamp: new Date().toISOString(),
    level,
    service: SERVICE_NAME,
    message,
    ...meta
  };
  const line = JSON.stringify(entry);
  if (level === 'error') {
    console.error(line);
  } else {
    console.log(line);
  }
}

class UpstreamUnavailableError extends Error {
  constructor(serviceName, message, cause) {
    super(message);
    this.name = 'UpstreamUnavailableError';
    this.serviceName = serviceName;
    this.statusCode = 503;
    this.cause = cause;
  }
}

async function fetchUpstreamJson(serviceName, url, timeoutMs) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);

  try {
    const response = await fetch(url, {
      method: 'GET',
      headers: { Accept: 'application/json' },
      signal: controller.signal
    });

    if (!response.ok) {
      throw new UpstreamUnavailableError(
        serviceName,
        `${serviceName} responded with HTTP ${response.status}`
      );
    }

    try {
      return await response.json();
    } catch (parseErr) {
      throw new UpstreamUnavailableError(
        serviceName,
        `${serviceName} returned invalid JSON`,
        parseErr
      );
    }
  } catch (err) {
    if (err instanceof UpstreamUnavailableError) {
      throw err;
    }
    const reason = err.name === 'AbortError'
      ? `Request to ${serviceName} timed out after ${timeoutMs}ms`
      : `Unable to reach ${serviceName}: ${err.message}`;
    throw new UpstreamUnavailableError(serviceName, reason, err);
  } finally {
    clearTimeout(timer);
  }
}

function createMetrics(appVersion) {
  const register = new client.Registry();
  register.setDefaultLabels({ service: SERVICE_NAME, version: appVersion });
  client.collectDefaultMetrics({ register });

  const httpRequestsTotal = new client.Counter({
    name: 'http_requests_total',
    help: 'Total number of HTTP requests',
    labelNames: ['method', 'route', 'status_code', 'service', 'version'],
    registers: [register]
  });

  const httpRequestDurationSeconds = new client.Histogram({
    name: 'http_request_duration_seconds',
    help: 'Duration of HTTP requests in seconds',
    labelNames: ['method', 'route', 'status_code', 'service', 'version'],
    buckets: [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2, 5],
    registers: [register]
  });

  const httpErrors5xxTotal = new client.Counter({
    name: 'http_requests_errors_5xx_total',
    help: 'Total number of HTTP 5xx error responses',
    labelNames: ['method', 'route', 'service', 'version'],
    registers: [register]
  });

  const serviceHealthStatus = new client.Gauge({
    name: 'service_health_status',
    help: 'Service health status (1 = healthy, 0 = unhealthy)',
    labelNames: ['service', 'version'],
    registers: [register]
  });

  return {
    register,
    httpRequestsTotal,
    httpRequestDurationSeconds,
    httpErrors5xxTotal,
    serviceHealthStatus
  };
}

function createApp(options = {}) {
  const app = express();
  const appVersion = String(options.appVersion || process.env.APP_VERSION || 'v1');
  const metrics = createMetrics(appVersion);

  const productServiceUrl = (
    options.productServiceUrl ||
    process.env.PRODUCT_SERVICE_URL ||
    DEFAULT_PRODUCT_SERVICE_URL
  ).replace(/\/+$/, '');
  const orderServiceUrl = (
    options.orderServiceUrl ||
    process.env.ORDER_SERVICE_URL ||
    DEFAULT_ORDER_SERVICE_URL
  ).replace(/\/+$/, '');
  const productServiceHealthUrl = (
    options.productServiceHealthUrl ||
    process.env.PRODUCT_SERVICE_HEALTH_URL ||
    `${productServiceUrl}/health`
  );
  const orderServiceHealthUrl = (
    options.orderServiceHealthUrl ||
    process.env.ORDER_SERVICE_HEALTH_URL ||
    `${orderServiceUrl}/health`
  );
  const requestTimeoutMs = Number(
    options.requestTimeoutMs ||
    process.env.REQUEST_TIMEOUT_MS ||
    DEFAULT_REQUEST_TIMEOUT_MS
  );

  const state = {
    isReady: options.initialReady !== undefined ? options.initialReady : true,
    isShuttingDown: false
  };

  app.disable('x-powered-by');
  app.use(express.json());

  app.use((req, res, next) => {
    const startNs = process.hrtime.bigint();
    res.on('finish', () => {
      const durationSec = Number(process.hrtime.bigint() - startNs) / 1e9;
      const route = req.route && req.route.path ? req.route.path : req.path;
      const statusCode = String(res.statusCode);

      if (route !== '/metrics') {
        metrics.httpRequestsTotal.inc({
          method: req.method,
          route,
          status_code: statusCode,
          service: SERVICE_NAME,
          version: appVersion
        });
        metrics.httpRequestDurationSeconds.observe(
          {
            method: req.method,
            route,
            status_code: statusCode,
            service: SERVICE_NAME,
            version: appVersion
          },
          durationSec
        );
        if (res.statusCode >= 500) {
          metrics.httpErrors5xxTotal.inc({
            method: req.method,
            route,
            service: SERVICE_NAME,
            version: appVersion
          });
        }
      }

      log('info', 'HTTP request completed', {
        method: req.method,
        path: req.originalUrl,
        statusCode: res.statusCode,
        version: appVersion,
        durationMs: Math.round(durationSec * 1000)
      });
    });
    next();
  });

  app.get('/', (_req, res) => {
    res.status(200).json({
      application: 'ShopFlow',
      service: SERVICE_NAME,
      status: 'running',
      version: '1.0.0',
      appVersion,
      endpoints: [
        '/health',
        '/health/live',
        '/health/ready',
        '/metrics',
        '/products',
        '/orders'
      ]
    });
  });

  function handleLiveness(_req, res) {
    const healthy = state.isReady && !state.isShuttingDown;
    metrics.serviceHealthStatus.set({ service: SERVICE_NAME, version: appVersion }, healthy ? 1 : 0);

    if (!healthy) {
      return res.status(503).json({
        status: 'unhealthy',
        service: SERVICE_NAME,
        version: appVersion,
        ready: state.isReady,
        shuttingDown: state.isShuttingDown,
        timestamp: new Date().toISOString()
      });
    }

    return res.status(200).json({
      status: 'ok',
      service: SERVICE_NAME,
      version: appVersion,
      uptimeSeconds: Math.floor(process.uptime()),
      timestamp: new Date().toISOString()
    });
  }

  app.get('/health', handleLiveness);
  app.get('/health/live', handleLiveness);

  app.get('/health/ready', async (_req, res) => {
    if (!state.isReady || state.isShuttingDown) {
      return res.status(503).json({
        status: 'not_ready',
        service: SERVICE_NAME,
        timestamp: new Date().toISOString()
      });
    }

    const checks = await Promise.allSettled([
      fetchUpstreamJson('product-service', productServiceHealthUrl, requestTimeoutMs),
      fetchUpstreamJson('order-service', orderServiceHealthUrl, requestTimeoutMs)
    ]);

    const dependencies = {
      'product-service': checks[0].status === 'fulfilled' ? 'ok' : 'unavailable',
      'order-service': checks[1].status === 'fulfilled' ? 'ok' : 'unavailable'
    };

    const allHealthy = checks.every((result) => result.status === 'fulfilled');
    return res.status(allHealthy ? 200 : 503).json({
      status: allHealthy ? 'ready' : 'degraded',
      service: SERVICE_NAME,
      dependencies,
      timestamp: new Date().toISOString()
    });
  });

  app.get('/metrics', async (_req, res, next) => {
    try {
      const healthy = state.isReady && !state.isShuttingDown;
      metrics.serviceHealthStatus.set({ service: SERVICE_NAME, version: appVersion }, healthy ? 1 : 0);
      res.set('Content-Type', metrics.register.contentType);
      res.status(200).send(await metrics.register.metrics());
    } catch (err) {
      next(err);
    }
  });

  function createProxyHandler(targetService, targetUrl) {
    return async (req, res, next) => {
      try {
        const data = await fetchUpstreamJson(targetService, targetUrl, requestTimeoutMs);
        return res.status(200).json({
          gateway: SERVICE_NAME,
          ...data
        });
      } catch (err) {
        if (err instanceof UpstreamUnavailableError) {
          log('error', 'Backend service unavailable', {
            method: req.method,
            path: req.originalUrl,
            targetService: err.serviceName,
            reason: err.message
          });
          return res.status(503).json({
            error: 'Service Unavailable',
            message: `${err.serviceName} is currently unavailable`,
            service: SERVICE_NAME,
            dependency: err.serviceName,
            timestamp: new Date().toISOString()
          });
        }
        return next(err);
      }
    };
  }

  app.get('/products', createProxyHandler('product-service', `${productServiceUrl}/products`));
  app.get('/orders', createProxyHandler('order-service', `${orderServiceUrl}/orders`));

  app.use((req, res) => {
    res.status(404).json({
      error: 'Not Found',
      message: `Route ${req.method} ${req.originalUrl} not found`,
      service: SERVICE_NAME,
      timestamp: new Date().toISOString()
    });
  });

  app.use((err, req, res, _next) => {
    log('error', 'Unhandled error processing request', {
      method: req.method,
      path: req.originalUrl,
      error: err.message
    });
    res.status(err.statusCode || 500).json({
      error: 'Internal Server Error',
      message: 'An unexpected error occurred in api-gateway',
      service: SERVICE_NAME,
      timestamp: new Date().toISOString()
    });
  });

  return { app, state, metrics };
}

function startServer(options = {}) {
  const port = Number(options.port || process.env.PORT || DEFAULT_PORT);
  const host = options.host || process.env.HOST || DEFAULT_HOST;
  const { app, state } = createApp({ ...options, initialReady: false });

  const server = app.listen(port, host, () => {
    state.isReady = true;
    const address = server.address();
    log('info', 'Service listening', { host, port: address ? address.port : port });
  });

  server.requestTimeout = 10000;
  server.headersTimeout = 11000;
  server.keepAliveTimeout = 5000;

  server.on('error', (err) => {
    state.isReady = false;
    log('error', 'HTTP server error', { error: err.message });
    process.exitCode = 1;
  });

  server.on('close', () => {
    state.isReady = false;
  });

  function shutdown(signal) {
    if (state.isShuttingDown) {
      return;
    }
    state.isShuttingDown = true;
    state.isReady = false;
    log('info', 'Shutdown signal received, draining connections', { signal });

    if (typeof server.closeIdleConnections === 'function') {
      server.closeIdleConnections();
    }

    const forceTimer = setTimeout(() => {
      log('error', 'Forced shutdown after timeout');
      process.exit(1);
    }, 10000);
    forceTimer.unref();

    server.close((err) => {
      clearTimeout(forceTimer);
      if (err) {
        log('error', 'Error closing HTTP server', { error: err.message });
        process.exit(1);
      }
      log('info', 'HTTP server closed cleanly');
      process.exit(0);
    });
  }

  process.on('SIGTERM', () => shutdown('SIGTERM'));
  process.on('SIGINT', () => shutdown('SIGINT'));

  return { app, server, state };
}

if (require.main === module) {
  startServer();
}

module.exports = {
  SERVICE_NAME,
  UpstreamUnavailableError,
  fetchUpstreamJson,
  createApp,
  startServer
};
