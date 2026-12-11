const express = require('express');

const SERVICE_NAME = 'product-service';
const DEFAULT_PORT = 3001;
const DEFAULT_HOST = '0.0.0.0';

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

function createApp(options = {}) {
  const app = express();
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

  function handleHealthCheck(_req, res) {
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

  app.get('/health', handleHealthCheck);
  app.get('/health/live', handleHealthCheck);
  app.get('/health/ready', handleHealthCheck);

  app.get('/products', (_req, res) => {
    res.status(200).json({
      service: SERVICE_NAME,
      count: SAMPLE_PRODUCTS.length,
      products: SAMPLE_PRODUCTS
    });
  });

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
      message: 'An unexpected error occurred in product-service',
      service: SERVICE_NAME,
      timestamp: new Date().toISOString()
    });
  });

  return { app, state };
}

function startServer(options = {}) {
  const port = Number(options.port || process.env.PORT || DEFAULT_PORT);
  const host = options.host || process.env.HOST || DEFAULT_HOST;
  const { app, state } = createApp({ initialReady: false });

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
  SAMPLE_PRODUCTS,
  createApp,
  startServer
};
