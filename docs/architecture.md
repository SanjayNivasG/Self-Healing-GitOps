# ShopFlow Architecture (Phase 1)

This document explains how the three microservices in **ShopFlow** communicate, how Docker networking isolates internal services, and how reliability patterns (timeouts, health checks, graceful shutdown) work together.

---

## 1. High-Level Request Flow

```
Client (Browser / curl / PowerShell)
   │
   │  HTTP :3000 (host port mapped to container port 3000)
   ▼
┌──────────────────────────────────────────────────────────┐
│                 Docker Bridge Network                    │
│                   (shopflow-network)                     │
│                                                          │
│  ┌────────────────────────────────────────────────────┐  │
│  │           api-gateway (port 3000)                  │  │
│  │  Routes: /, /health, /health/live, /health/ready,  │  │
│  │          /products, /orders                        │  │
│  └───────────┬──────────────────────────┬─────────────┘  │
│              │                          │                │
│   http://product-service:3001   http://order-service:3002│
│   (Docker DNS + 3s timeout)     (Docker DNS + 3s timeout)│
│              ▼                          ▼                │
│  ┌──────────────────────┐    ┌────────────────────────┐  │
│  │   product-service    │    │     order-service      │  │
│  │  (internal :3001)    │    │    (internal :3002)    │  │
│  │  /health, /products  │    │    /health, /orders    │  │
│  └──────────────────────┘    └────────────────────────┘  │
└──────────────────────────────────────────────────────────┘
```

### Step-by-Step Communication Flow

1. **Client sends a request** to `http://localhost:3000/products` (or `/orders`).
2. **Docker port forwarding** (`ports: "3000:3000"`) routes host port `3000` to port `3000` inside `shopflow-api-gateway`.
3. **API Gateway logs the request** and calls `fetchUpstreamJson('product-service', 'http://product-service:3001/products', 3000)`.
4. **Docker embedded DNS** resolves the hostname `product-service` to the private container IP address on `shopflow-network`.
5. **Product Service** handles `GET /products`, returns HTTP `200` with JSON product data.
6. **API Gateway** merges `"gateway": "api-gateway"` into the JSON response and returns HTTP `200` to the client.
7. **If a backend is down or slow (> 3000 ms)**:
   - `AbortController` aborts hung requests after `REQUEST_TIMEOUT_MS` (default `3000` ms).
   - The gateway logs the failure as structured JSON to `stderr` and returns **HTTP `503 Service Unavailable`** instead of hanging or crashing.

---

## 2. Why Docker DNS Instead of `localhost`?

Inside a Docker container, `localhost` (`127.0.0.1`) refers to **that container itself**, not your Windows laptop and not other containers.

- **Without Docker DNS**: If `api-gateway` tried to call `http://localhost:3001`, it would connect to port `3001` inside the `api-gateway` container, fail with `ECONNREFUSED`, and return `503`.
- **With Docker DNS**: Every service on the custom bridge network (`shopflow-network`) is automatically registered by its Compose service name (`product-service`, `order-service`). Even if a container restarts and gets a new internal IP address, Docker DNS resolves the service name to the current IP.
- **Note on Docker's default bridge vs custom bridge**: Docker's legacy default `bridge` network does *not* provide automatic service-name DNS resolution. Defining a dedicated `shopflow-network` in `docker-compose.yml` enables automatic DNS lookup between containers.

---

## 3. Port Exposure & Network Isolation

| Service | Container Port (`EXPOSE`) | Host Port (`ports:`) | Reachable From Host? | Reachable Inside `shopflow-network`? |
|---|---|---|---|---|
| `api-gateway` | `3000` | `3000:3000` | Yes (`http://localhost:3000`) | Yes (`http://api-gateway:3000`) |
| `product-service` | `3001` | None (internal only) | No | Yes (`http://product-service:3001`) |
| `order-service` | `3002` | None (internal only) | No | Yes (`http://order-service:3002`) |

### `EXPOSE` vs `ports:`
- `EXPOSE 3001` in a `Dockerfile` is metadata documenting which port the container process listens on. It does **not** publish the port to your host machine.
- `expose: ["3001"]` in `docker-compose.yml` makes the port accessible to other containers on the same Docker network without exposing it to the host.
- `ports: ["3000:3000"]` publishes container port `3000` onto your Windows host so clients outside Docker can access the API Gateway.
- **Real-world analogy**: In a secure office building, visitors enter only through the front reception desk (`api-gateway` on port `3000`), while internal departments (`product-service`, `order-service`) sit behind badge-locked doors (`shopflow-network`).

---

## 4. Health Checks: Liveness vs. Readiness

Phase 1 implements distinct health endpoints to prepare for Kubernetes `livenessProbe` and `readinessProbe` in later phases:

| Endpoint | Purpose | Behavior in ShopFlow |
|---|---|---|
| `GET /health` & `GET /health/live` | **Liveness** — Is this container's HTTP server alive and able to serve requests? | Returns `200` only after `app.listen()` succeeds and while `isShuttingDown === false`. Returns `503` during startup before listening, on server error/close, or during `SIGTERM`/`SIGINT` shutdown. |
| `GET /health/ready` | **Readiness** — Should load balancers route traffic to this instance? | On `api-gateway`, verifies both gateway state **and** probes `product-service/health` and `order-service/health`. Returns `200` (`ready`) when all are healthy, or `503` (`degraded`) if either backend is down. |

### Why Separate Liveness and Readiness?
If `product-service` briefly restarts, `api-gateway` itself is **not broken**—restarting `api-gateway` would make the outage worse!
- **Liveness** (`/health`, `/health/live`) stays `200` so Docker/Kubernetes does not kill and restart a healthy gateway.
- **Readiness** (`/health/ready`) returns `503` so a load balancer or orchestrator knows downstream dependencies are degraded.

---

## 5. Graceful Shutdown & `0.0.0.0` Binding

1. **Listening on `0.0.0.0`**:
   - Binding to `127.0.0.1` inside a container only accepts traffic from inside that same container. Port forwarding from the host and requests from peer containers arrive on the container's virtual network interface (`eth0`), so every service binds to `0.0.0.0`.
2. **Graceful Shutdown (`SIGTERM` / `SIGINT`)**:
   - When Docker stops a container (`docker compose stop` or `down`), it sends `SIGTERM` and waits before sending `SIGKILL`.
   - Each service immediately flips `isShuttingDown = true` and `isReady = false` (causing `/health` to return `503`), closes idle keep-alive sockets (`server.closeIdleConnections()`), lets in-flight requests finish via `server.close()`, and exits `0` cleanly (with a 10-second forced timeout fallback).
