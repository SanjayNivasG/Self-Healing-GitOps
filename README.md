# ShopFlow — Self-Healing GitOps Platform (Phase 1)

**ShopFlow** is a three-microservice e-commerce backend built as the foundation for a **Self-Healing GitOps Platform with Automated Canary Rollbacks**.

In **Phase 1**, the focus is on building reliable, observable, cleanly containerized Node.js microservices running locally via **Docker** and **Docker Compose** before introducing Kubernetes, CI/CD, GitOps, and automated canary rollbacks in later phases.

---

## 1. Problem Statement

Modern distributed applications fail in subtle ways: a single slow or crashed backend service can hang an entire API gateway, inconsistent local environments break deployments, and containers without proper health probes or graceful shutdown drop in-flight user requests during restarts.

Before automating deployments and self-healing rollbacks in Kubernetes, the application services themselves must be cloud-native: stateless, properly containerized, network-isolated, observable via health probes, and resilient to downstream failures.

---

## 2. Why This Project Is Needed in DevOps

Real-world DevOps engineering is not just writing YAML pipelines—it starts with understanding how services run, communicate, fail, and recover:

- **Reproducible builds** via `Dockerfile` and `package-lock.json`.
- **Service isolation & internal DNS** via Docker bridge networks instead of hardcoded `localhost`.
- **Liveness vs. readiness probes** so orchestrators know *when* a container is alive vs. *when* it can safely serve traffic.
- **Graceful failure handling** (HTTP `503`, timeouts, structured JSON logs, `SIGTERM` draining) so future canary analysis has accurate error signals to trigger automated rollbacks.

---

## 3. Architecture

```
Client (Host :3000)
   │
   ▼
api-gateway (:3000, published to host)
   ├── GET /products ──► http://product-service:3001/products  (internal Docker network)
   └── GET /orders   ──► http://order-service:3002/orders      (internal Docker network)
```

For a deep dive into DNS resolution, port isolation, liveness vs. readiness, and failure flows, see [docs/architecture.md](file:///F:/Self-Healing-GitOps/docs/architecture.md).

---

## 4. Microservice Explanation

| Service | Port | Exposure | Responsibility |
|---|---|---|---|
| **API Gateway** (`services/api-gateway`) | `3000` | Host `3000:3000` | Single entry point for clients. Routes `/products` and `/orders` to internal backends with 3s timeouts, logs requests/errors, checks readiness, and returns HTTP `503` if a backend is unavailable. |
| **Product Service** (`services/product-service`) | `3001` | Internal only (`shopflow-network`) | Serves in-memory ShopFlow product catalog JSON (`id`, `name`, `price`, `category`, `inStock`) and exposes health endpoints. |
| **Order Service** (`services/order-service`) | `3002` | Internal only (`shopflow-network`) | Serves in-memory ShopFlow order data JSON (`id`, `product`, `quantity`, `status`, `totalPrice`) and exposes health endpoints. |

---

## 5. Technology Stack

- **Runtime**: Node.js `26.14.0` (`node:26-alpine` in Docker)
- **Web Framework**: Express.js (`^4.21.2`)
- **Testing**: Node.js built-in test runner (`node --test`) + PowerShell integration script
- **Containerization**: Docker (`29.8.2`) & Docker Compose (`v5.5.1`)
- **Shell / Host**: Windows 11 & PowerShell

---

## 6. Project Structure

```text
Self-Healing-GitOps/
├── .github/
│   └── workflows/
│       └── ci.yml
├── kind/
│   └── cluster-config.yaml
├── k8s/
│   ├── namespace.yaml
│   ├── api-gateway/
│   │   ├── deployment.yaml
│   │   └── service.yaml
│   ├── product-service/
│   │   ├── deployment.yaml
│   │   └── service.yaml
│   └── order-service/
│       ├── deployment.yaml
│       └── service.yaml
├── services/
│   ├── api-gateway/
│   │   ├── test/
│   │   │   └── index.test.js
│   │   ├── .dockerignore
│   │   ├── Dockerfile
│   │   ├── index.js
│   │   ├── package.json
│   │   └── package-lock.json
│   ├── product-service/
│   │   ├── test/
│   │   │   └── index.test.js
│   │   ├── .dockerignore
│   │   ├── Dockerfile
│   │   ├── index.js
│   │   ├── package.json
│   │   └── package-lock.json
│   └── order-service/
│       ├── test/
│       │   └── index.test.js
│       ├── .dockerignore
│       ├── Dockerfile
│       ├── index.js
│       ├── package.json
│       └── package-lock.json
├── docs/
│   ├── architecture.md
│   ├── phase1-setup.md
│   ├── phase2-kubernetes.md
│   └── phase2-ci.md
├── scripts/
│   ├── deploy-k8s.ps1
│   ├── setup-kind.ps1
│   ├── test-services.ps1
│   └── verify-k8s.ps1
├── .env.example
├── .gitignore
├── docker-compose.yml
└── README.md
```

---

## 7. Prerequisites

- Windows 11 with PowerShell
- Node.js 26+ and npm 11+
- Git 2.52+
- Docker Desktop (Docker Engine + Docker Compose v5+)

---

## 8. Installation Instructions

1. Clone or open the repository at `F:\Self-Healing-GitOps`.
2. Install Node.js dependencies for each service (required for local unit tests and lockfile integrity):

```powershell
npm --prefix services/product-service install
npm --prefix services/order-service install
npm --prefix services/api-gateway install
```

3. (Optional, for running directly on Windows without Docker) copy `.env.example` to `.env` and adjust ports/URLs as needed.

---

## 9. Docker Compose Commands

| Action | Command |
|---|---|
| Validate Compose file | `docker compose config` |
| Build images and start all services | `docker compose up --build -d` |
| Check running containers & health | `docker compose ps` |
| View logs from all services | `docker compose logs -f` |
| View logs for one service | `docker compose logs -f api-gateway` |
| Stop and remove containers & network | `docker compose down` |
| Rebuild without cache | `docker compose build --no-cache` |

---

## 10. API Endpoint Documentation

All external traffic enters through the API Gateway at `http://localhost:3000`:

| Method | Endpoint | Description | Success Response | Error Response |
|---|---|---|---|---|
| `GET` | `/` | Gateway metadata & endpoint list | `200 OK` JSON | — |
| `GET` | `/health` | Gateway liveness check | `200 OK` (`status: "ok"`) | `503` if shutting down / not ready |
| `GET` | `/health/live` | Explicit liveness endpoint | `200 OK` | `503` if shutting down / not ready |
| `GET` | `/health/ready` | Gateway + backend readiness check | `200 OK` (`status: "ready"`) | `503` (`status: "degraded"`) if any backend is down |
| `GET` | `/products` | Proxies to `product-service:3001/products` | `200 OK` JSON with products | `503 Service Unavailable` if backend unreachable/timeout |
| `GET` | `/orders` | Proxies to `order-service:3002/orders` | `200 OK` JSON with orders | `503 Service Unavailable` if backend unreachable/timeout |
| `ANY` | `/*` | Unmatched routes | — | `404 Not Found` JSON |

Internal service endpoints (reachable inside `shopflow-network`):
- `product-service:3001`: `GET /health`, `GET /health/live`, `GET /health/ready`, `GET /products`
- `order-service:3002`: `GET /health`, `GET /health/live`, `GET /health/ready`, `GET /orders`

---

## 11. Testing Instructions

### Automated Unit & Integration Tests (`node --test`)

```powershell
npm --prefix services/product-service test
npm --prefix services/order-service test
npm --prefix services/api-gateway test
```

### Live Container Integration Tests (PowerShell)

With Docker Compose running (`docker compose up --build -d`):

```powershell
.\scripts\test-services.ps1
```

To also verify that the API Gateway returns `503` when `product-service` stops and recovers automatically when restarted:

```powershell
.\scripts\test-services.ps1 -TestBackendFailure
```

---

## 12. Troubleshooting

See the full troubleshooting table and beginner explanations in [docs/phase1-setup.md](file:///F:/Self-Healing-GitOps/docs/phase1-setup.md).

Quick checks when something fails:
1. Confirm Docker Desktop is running: `docker info`
2. Check container status and health: `docker compose ps`
3. Inspect container logs: `docker compose logs api-gateway product-service order-service`
4. Verify no other app is bound to port `3000`: `netstat -ano | findstr :3000`

---

## 13. Phase 2: Local Kubernetes (Kind) & GitHub Actions CI

ShopFlow can also be deployed to a local single-node **Kind** Kubernetes cluster (while keeping Phase 1 Docker Compose intact on port `3000`, Kubernetes exposes `api-gateway` on `http://localhost:30080` via Kind `NodePort` mapping).

### Deploy & Verify on Kind

```powershell
.\scripts\setup-kind.ps1
.\scripts\deploy-k8s.ps1
.\scripts\verify-k8s.ps1
```

Optional port-forwarding (start in foreground and press `Ctrl+C` to stop):

```powershell
kubectl port-forward -n shopflow svc/api-gateway 8080:3000
```

See detailed guides:
- [docs/phase2-kubernetes.md](file:///F:/Self-Healing-GitOps/docs/phase2-kubernetes.md)
- [docs/phase2-ci.md](file:///F:/Self-Healing-GitOps/docs/phase2-ci.md)

---

## 14. Current Project Progress

- **Phase 1 (25%) — Application & Containerization**: **Complete**
  - Three independent Express.js microservices (`api-gateway`, `product-service`, `order-service`)
  - Non-root `node:26-alpine` Dockerfiles and `.dockerignore` files
  - `docker-compose.yml` with bridge networking, internal backend isolation, health checks, dependency ordering, and resource limits
  - Automated Node.js unit/integration tests and PowerShell end-to-end verification script
- **Phase 2 (50%) — Kubernetes (Kind) & GitHub Actions CI**: **Implemented**
  - Single-node Kind cluster configuration ([kind/cluster-config.yaml](file:///F:/Self-Healing-GitOps/kind/cluster-config.yaml))
  - Dedicated `shopflow` namespace, Deployments, ClusterIP/NodePort Services, resource requests/limits, and `/health/live` + `/health/ready` probes
  - Automated PowerShell scripts (`setup-kind.ps1`, `deploy-k8s.ps1`, `verify-k8s.ps1`)
  - GitHub Actions CI workflow ([.github/workflows/ci.yml](file:///F:/Self-Healing-GitOps/.github/workflows/ci.yml)) running tests, building Docker images, and publishing to GHCR on `main`

---

## 15. Upcoming Phases

- **Phase 3**: GitOps continuous delivery with Argo CD and Terraform infrastructure/bootstrap
- **Phase 4**: Observability (Prometheus & Grafana), automated canary rollouts (Argo Rollouts), failure injection, and self-healing rollbacks
