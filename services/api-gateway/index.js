const express = require('express');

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

function createApp(options = {}) {
  const app = express();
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
    const start = Date.now();
    res.on('finish', () => {
      log('info', 'HTTP request completed', {
        method: req.method,
        path: req.originalUrl,
        statusCode: res.statusCode,
        durationMs: Date.now() - start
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
      endpoints: [
        '/health',
        '/health/live',
        '/health/ready',
        '/products',
        '/orders'
      ]
    });
  });

  function handleLiveness(_req, res) {
    if (!state.isReady || state.isShuttingDown) {
      return res.status(503).json({
        status: 'unhealthy',
        service: SERVICE_NAME,
        ready: state.isReady,
        shuttingDown: state.isShuttingDown,
        timestamp: new Date().toISOString()
      });
    }

    return res.status(200).json({
      status: 'ok',
      service: SERVICE_NAME,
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
      fetchUpstreamJson('product-service', `${productServiceUrl}/health`, requestTimeoutMs),
      fetchUpstreamJson('order-service', `${orderServiceUrl}/health`, requestTimeoutMs)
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

  return { app, state };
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
