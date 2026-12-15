const express = require('express');
const client = require('prom-client');

const SERVICE_NAME = 'product-service';
const DEFAULT_PORT = 3001;
const DEFAULT_HOST = '0.0.0.0';
const VALID_FAILURE_MODES = new Set(['none', 'error', 'latency', 'intermittent']);

const SAMPLE_PRODUCTS = [
  {
    id: 'prod-101',
    name: 'Mechanical Keyboard',
    price: 89.99,
    category: 'Electronics',
    inStock: true
  },
  {
    id: 'prod-102',
    name: 'Ergonomic Wireless Mouse',
    price: 49.99,
    category: 'Electronics',
    inStock: true
  },
  {
    id: 'prod-103',
    name: 'USB-C Docking Station',
    price: 129.99,
    category: 'Accessories',
    inStock: true
  },
  {
    id: 'prod-104',
    name: '27-inch 4K Monitor',
    price: 349.00,
    category: 'Displays',
    inStock: true
  },
  {
    id: 'prod-105',
    name: 'Laptop Aluminum Stand',
    price: 39.50,
    category: 'Accessories',
    inStock: false
  }
];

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

function parseFailureConfig(options = {}) {
  const rawMode = String(
    options.failureMode !== undefined
      ? options.failureMode
      : process.env.FAILURE_MODE || 'none'
  ).toLowerCase();
  const failureMode = VALID_FAILURE_MODES.has(rawMode) ? rawMode : 'none';

  const rawRate = options.failureRate !== undefined
    ? options.failureRate
    : process.env.FAILURE_RATE;
  let failureRate = rawRate !== undefined && rawRate !== ''
    ? Number(rawRate)
    : (failureMode === 'error' ? 1 : 0);
  if (!Number.isFinite(failureRate) || failureRate < 0) {
    failureRate = 0;
  } else if (failureRate > 1) {
    failureRate = 1;
  }

  const rawLatency = options.artificialLatencyMs !== undefined
    ? options.artificialLatencyMs
    : process.env.ARTIFICIAL_LATENCY_MS;
  let artificialLatencyMs = rawLatency !== undefined && rawLatency !== ''
    ? Number(rawLatency)
    : 0;
  if (!Number.isFinite(artificialLatencyMs) || artificialLatencyMs < 0) {
    artificialLatencyMs = 0;
  }

  return { failureMode, failureRate, artificialLatencyMs };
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

function delayWithAbort(ms, req) {
  return new Promise((resolve) => {
    const timer = setTimeout(() => {
      req.off('close', onClose);
      resolve();
    }, ms);
    function onClose() {
      clearTimeout(timer);
      resolve();
    }
    req.once('close', onClose);
  });
}

function createApp(options = {}) {
  const app = express();
  const appVersion = String(options.appVersion || process.env.APP_VERSION || 'v1');
  const failureConfig = parseFailureConfig(options);
  const randomFn = typeof options.randomFn === 'function' ? options.randomFn : Math.random;
  const metrics = createMetrics(appVersion);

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

  function handleHealthCheck(_req, res) {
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

  app.get('/health', handleHealthCheck);
  app.get('/health/live', handleHealthCheck);
  app.get('/health/ready', handleHealthCheck);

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

  app.get('/products', async (req, res) => {
    const { failureMode, failureRate, artificialLatencyMs } = failureConfig;

    if (
      artificialLatencyMs > 0 &&
      (failureMode === 'latency' || failureMode === 'intermittent')
    ) {
      await delayWithAbort(artificialLatencyMs, req);
      if (res.writableEnded) {
        return;
      }
    }

    const shouldFail =
      (failureMode === 'error' || failureMode === 'intermittent') &&
      randomFn() < failureRate;

    if (shouldFail) {
      log('error', 'Injected failure triggered on /products', {
        failureMode,
        failureRate,
        version: appVersion
      });
      return res.status(500).json({
        error: 'Internal Server Error',
        message: 'Injected failure in product-service',
        service: SERVICE_NAME,
        version: appVersion,
        failureMode,
        timestamp: new Date().toISOString()
      });
    }

    return res.status(200).json({
      service: SERVICE_NAME,
      version: appVersion,
      count: SAMPLE_PRODUCTS.length,
      products: SAMPLE_PRODUCTS
    });
  });

  app.use((req, res) => {
    res.status(404).json({
      error: 'Not Found',
      message: `Route ${req.method} ${req.originalUrl} not found`,
      service: SERVICE_NAME,
      version: appVersion,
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
      message: 'An unexpected error occurred in product-service',
      service: SERVICE_NAME,
      version: appVersion,
      timestamp: new Date().toISOString()
    });
  });

  return { app, state, metrics, failureConfig };
}

function startServer(options = {}) {
  const port = Number(options.port || process.env.PORT || DEFAULT_PORT);
  const host = options.host || process.env.HOST || DEFAULT_HOST;
  const { app, state, failureConfig } = createApp({ ...options, initialReady: false });

  const server = app.listen(port, host, () => {
    state.isReady = true;
    const address = server.address();
    log('info', 'Service listening', {
      host,
      port: address ? address.port : port,
      failureMode: failureConfig.failureMode,
      failureRate: failureConfig.failureRate,
      artificialLatencyMs: failureConfig.artificialLatencyMs
    });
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
  SAMPLE_PRODUCTS,
  parseFailureConfig,
  createApp,
  startServer
};
