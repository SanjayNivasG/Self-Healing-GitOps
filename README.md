# ShopFlow — Self-Healing GitOps Platform with Automated Canary Rollbacks

**ShopFlow** is a three-microservice Node.js e-commerce backend built to demonstrate production-style **GitOps continuous delivery**, **weighted canary deployments**, and **metric-driven automatic rollbacks** on Kubernetes.

Instead of releasing new code directly to 100% of users, every update passes automated CI tests, deploys declaratively through **Argo CD**, shifts traffic incrementally via **Argo Rollouts** and **ingress-nginx** (`20%` → `50%` → `100%`), and rolls back automatically if **Prometheus** detects elevated HTTP `5xx` error rates or latency regressions.

---

## Table of Contents

1. [Problem Statement & Why This Matters](#1-problem-statement--why-this-matters)
2. [How the Platform Works](#2-how-the-platform-works)
3. [Microservices & API Endpoints](#3-microservices--api-endpoints)
4. [Technology Stack](#4-technology-stack)
5. [Repository Structure](#5-repository-structure)
6. [Prerequisites](#6-prerequisites)
7. [Step-by-Step Setup & Running Locally](#7-step-by-step-setup--running-locally)
8. [Deploying to Kubernetes (Kind), GitOps & Monitoring](#8-deploying-to-kubernetes-kind-gitops--monitoring)
9. [Running Canary & Self-Healing Rollback Demos](#9-running-canary--self-healing-rollback-demos)
10. [Accessing Dashboards Safely](#10-accessing-dashboards-safely)
11. [Security & Secrets Handling](#11-security--secrets-handling)
12. [Troubleshooting](#12-troubleshooting)

---

## 1. Problem Statement & Why This Matters

In traditional CI/CD pipelines, passing startup health checks triggers an immediate rolling update across 100% of pods. Subtle runtime defects—such as intermittent HTTP `500` errors or slow responses under load—still impact every user until someone manually notices alerts and triggers a rollback.

ShopFlow solves this by combining:
- **Reproducible containers**: Non-root `node:26-alpine` images built from locked dependencies (`package-lock.json`).
- **Pull-based GitOps**: Argo CD reconciles cluster state from Git and repairs manual drift automatically.
- **Weighted canary routing**: `ingress-nginx` shifts exact HTTP traffic percentages (`20%`, then `50%`) between stable and canary pods.
- **Closed-fail SLO verification**: Prometheus evaluates availability, `5xx` error rate (`< 5%`), and `p95` latency (`< 500ms`) every `10s`. Missing metrics never pass blindly.
- **Automatic rollback**: Unhealthy canary releases are aborted within seconds, restoring `100%` traffic to the stable version without human intervention.

---

## 2. How the Platform Works

```text
Developer Push (main)
  ├── GitHub Actions CI (.github/workflows/ci.yml)
  │     ├── Runs syntax checks & 20 unit tests across all 3 services
  │     ├── Validates docker-compose.yml
  │     └── Builds & pushes immutable sha-<commit> images to GHCR
  │
  └── Argo CD (argocd namespace)
        └── Watches gitops/shopflow/ and syncs Rollout, Services, Ingress, AnalysisTemplate

Client (http://localhost:30080)
  └──► api-gateway (:3000)
         ├──► order-service (:3002 ClusterIP)
         └──► ingress-nginx-controller (:80)
                ├── 80% ──► product-service-stable (v1)
                └── 20% ──► product-service-canary (v2)
                                │
Prometheus (:9090, 5s scrape) ◄─┴── GET /metrics (prom-client) on all pods
  ├──► Grafana Dashboard (:3005 via local port-forward)
  └──► Argo Rollouts AnalysisRun (every 10s after 15s initialDelay)
         ├── 5xx < 5% AND p95 < 500ms ──► Promote canary to 100%
         └── 5xx >= 5% OR p95 >= 500ms ─► Auto-abort rollout (canary weight -> 0%)
```

### Key Design Choices
- **Liveness vs. Readiness**: `/health/live` verifies the HTTP server process is running; `/health/ready` on `api-gateway` also checks downstream backend connectivity. If `product-service` restarts, `kubelet` does not restart a healthy `api-gateway`.
- **Graceful Shutdown**: On `SIGTERM`/`SIGINT`, services mark readiness `503` immediately, close idle keep-alive sockets, drain active requests, and exit cleanly.
- **Ingress-Based Canary Weights**: Instead of scaling multiple redundant replicas, Argo Rollouts patches `nginx.ingress.kubernetes.io/canary-weight` annotations so even a single-node local cluster achieves true HTTP percentage splitting.

---

## 3. Microservices & API Endpoints

| Service | Port | Exposure | Responsibility |
|---|---|---|---|
| `api-gateway` | `3000` | Host `:3000` (Compose) / `NodePort :30080` (Kind) | Single client entry point; calls backends with 3s `AbortController` timeouts and returns `503` if unavailable. |
| `product-service` | `3001` | Internal (`ClusterIP` / `shopflow-network`) | Serves sample catalog JSON and supports controlled failure injection (disabled by default). |
| `order-service` | `3002` | Internal (`ClusterIP` / `shopflow-network`) | Serves sample order JSON. |

### Gateway Endpoints

| Method | Path | Description | Success | Failure |
|---|---|---|---|---|
| `GET` | `/` | Gateway metadata & available endpoints | `200 OK` | — |
| `GET` | `/health` | Liveness status | `200 OK` | `503` if shutting down |
| `GET` | `/health/live` | Explicit Kubernetes liveness probe | `200 OK` | `503` if shutting down |
| `GET` | `/health/ready` | Gateway + backend readiness probe | `200 OK` | `503` (`degraded`) if backend down |
| `GET` | `/metrics` | Prometheus metrics (`prom-client`) | `200 OK` | — |
| `GET` | `/products` | Proxies to `product-service` | `200 OK` | `503 Service Unavailable` |
| `GET` | `/orders` | Proxies to `order-service` | `200 OK` | `503 Service Unavailable` |
| `ANY` | `/*` | Unmatched routes | — | `404 Not Found` |

---

## 4. Technology Stack

- **Application**: Node.js `26`, Express.js, `prom-client`, `node --test`
- **Containers**: Docker, Docker Compose (`node:26-alpine`, non-root `appuser`)
- **Kubernetes & Traffic**: Kind (single-node local cluster), `kubectl`, `ingress-nginx`
- **CI/CD & Progressive Delivery**: GitHub Actions, GitHub Container Registry (`ghcr.io`), Argo CD, Argo Rollouts
- **Observability**: Prometheus (`5s` scrape interval), Grafana (`shopflow-canary-overview` dashboard)
- **Automation**: Windows PowerShell scripts (`scripts/`)

---

## 5. Repository Structure

```text
Self-Healing-GitOps-with-automated-canary-RollBacks/
├── .github/workflows/ci.yml      # Matrix tests, Docker Buildx builds, GHCR publish
├── argocd/applications/          # Argo CD Application manifest
├── gitops/shopflow/              # GitOps Rollout, Services, Ingress, AnalysisTemplate
├── k8s/                          # Baseline Phase 2 Kubernetes Deployments & Services
├── kind/cluster-config.yaml      # Single-node Kind cluster config (port 30080)
├── monitoring/                   # Prometheus, Grafana, and dashboard JSON
├── scripts/                      # Setup, verification, and canary rollback demo scripts
├── services/                     # Independent Node.js microservices, Dockerfiles, tests
├── .env.example                  # Sample local environment variables (non-Docker runs)
├── .gitignore                    # Excludes node_modules, .env, logs, IDE files
├── docker-compose.yml            # Local multi-container stack
└── README.md
```

---

## 6. Prerequisites

- Windows 10/11 with **PowerShell** (or adapt `.ps1` commands for bash on Linux/macOS)
- **Node.js 26+** and **npm 11+**
- **Git**
- **Docker Desktop** (Engine running, ~4 CPUs / ~4 GiB RAM recommended)
- **kubectl** and **kind** (`scripts/setup-kind.ps1` verifies both)

---

## 7. Step-by-Step Setup & Running Locally

### Step 1: Clone the Repository

```powershell
git clone https://github.com/SanjayNivasG/Self-Healing-GitOps-with-automated-canary-RollBacks.git
cd Self-Healing-GitOps-with-automated-canary-RollBacks
```

### Step 2: Install Dependencies & Run Unit Tests

```powershell
npm --prefix services/product-service install
npm --prefix services/order-service install
npm --prefix services/api-gateway install

npm --prefix services/product-service test
npm --prefix services/order-service test
npm --prefix services/api-gateway test
```

All 20 unit tests (`8` product-service, `5` order-service, `7` api-gateway) should pass.

### Step 3: Run with Docker Compose

Make sure **Docker Desktop** is running, then start all three containers:

```powershell
docker compose up --build -d
docker compose ps
```

Wait until all three containers report `(healthy)`, then run the integration test script:

```powershell
.\scripts\test-services.ps1
# Optional: stop product-service temporarily to verify 503 handling and recovery
.\scripts\test-services.ps1 -TestBackendFailure
```

Test in your browser:
- `http://localhost:3000/products`
- `http://localhost:3000/orders`
- `http://localhost:3000/metrics`

*(To run directly on your host without Docker, copy `.env.example` to `.env` and start each service with `npm --prefix services/<name> start`.)*

---

## 8. Deploying to Kubernetes (Kind), GitOps & Monitoring

### Step 1: Create the Kind Cluster & Load Images

```powershell
.\scripts\setup-kind.ps1
.\scripts\deploy-k8s.ps1
.\scripts\verify-k8s.ps1
```

### Step 2: Install Argo CD, ingress-nginx, Argo Rollouts & Monitoring

```powershell
.\scripts\install-argocd.ps1
.\scripts\install-argo-rollouts.ps1
.\scripts\install-monitoring.ps1
```

### Step 3: Tag & Load GitOps Images into Kind, Then Deploy

```powershell
docker tag self-healing-gitops-api-gateway:latest ghcr.io/sanjaynivasg/shopflow-api-gateway:v1.0.0
docker tag self-healing-gitops-order-service:latest ghcr.io/sanjaynivasg/shopflow-order-service:v1.0.0
docker tag self-healing-gitops-product-service:latest ghcr.io/sanjaynivasg/shopflow-product-service:v1.0.0
docker tag self-healing-gitops-product-service:latest ghcr.io/sanjaynivasg/shopflow-product-service:v1.1.0
docker tag self-healing-gitops-product-service:latest ghcr.io/sanjaynivasg/shopflow-product-service:v2.0.0-faulty
docker tag self-healing-gitops-product-service:latest ghcr.io/sanjaynivasg/shopflow-product-service:v2.0.1-latency

kind load docker-image ghcr.io/sanjaynivasg/shopflow-api-gateway:v1.0.0 --name shopflow-cluster
kind load docker-image ghcr.io/sanjaynivasg/shopflow-order-service:v1.0.0 --name shopflow-cluster
kind load docker-image ghcr.io/sanjaynivasg/shopflow-product-service:v1.0.0 --name shopflow-cluster
kind load docker-image ghcr.io/sanjaynivasg/shopflow-product-service:v1.1.0 --name shopflow-cluster
kind load docker-image ghcr.io/sanjaynivasg/shopflow-product-service:v2.0.0-faulty --name shopflow-cluster
kind load docker-image ghcr.io/sanjaynivasg/shopflow-product-service:v2.0.1-latency --name shopflow-cluster
```

Switch `product-service` from the baseline Deployment to the Argo Rollout and register Argo CD:

```powershell
kubectl delete deployment product-service -n shopflow --ignore-not-found
kubectl delete service product-service -n shopflow --ignore-not-found
kubectl apply -R -f gitops/shopflow
kubectl apply -f argocd/applications/shopflow.yaml
```

### Step 4: Verify Everything End-to-End

```powershell
.\scripts\verify-final-project.ps1
```

The Kubernetes API Gateway is now reachable at `http://localhost:30080/products` and `http://localhost:30080/orders`.

---

## 9. Running Canary & Self-Healing Rollback Demos

`product-service` supports controlled failure injection via environment variables (disabled by default: `FAILURE_MODE=none`, `FAILURE_RATE=0`, `ARTIFICIAL_LATENCY_MS=0`). Failure injection affects only `GET /products` while keeping `/health/*` and `/metrics` responsive so Prometheus triggers metric-driven canary rollbacks rather than `CrashLoopBackOff` restarts.

Run each demo in PowerShell:

```powershell
# 1. Healthy Canary Promotion (v1.0.0 -> v1.1.0 at 20% -> 50% -> 100%)
.\scripts\demo-healthy-release.ps1

# 2. Scenario A: HTTP 500 Faulty Canary -> Prometheus 5xx > 5% -> Automatic Abort
.\scripts\demo-failed-canary.ps1

# 3. Scenario B: High Latency Canary (1500ms) -> Prometheus p95 > 500ms -> Automatic Abort
.\scripts\demo-latency-canary.ps1

# 4. Restore Clean Healthy v1.0.0 Baseline
.\scripts\reset-demo.ps1
```

Watch rollout progress live anytime with:

```powershell
kubectl argo rollouts get rollout product-service -n shopflow --watch
```

---

## 10. Accessing Dashboards Safely

User traffic uses `NodePort` (`30080`) + `ingress-nginx`, while internal admin/monitoring UIs remain `ClusterIP`-only and are opened on demand via local `kubectl port-forward` (run each in its own PowerShell tab; press `Ctrl+C` to close):

```powershell
# Grafana Dashboard (http://localhost:3005)
kubectl port-forward -n monitoring svc/grafana 3005:3000

# Prometheus UI (http://localhost:9090)
kubectl port-forward -n monitoring svc/prometheus-server 9090:9090

# Argo CD UI (https://localhost:8443, username: admin)
kubectl port-forward svc/argocd-server -n argocd 8443:443
```

To retrieve the auto-generated initial Argo CD `admin` password locally:

```powershell
$b64 = kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}"
[System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($b64))
```

---

## 11. Security & Secrets Handling

- **No committed secrets**: `.env` files are ignored via [`.gitignore`](.gitignore); only [`.env.example`](.env.example) is tracked.
- **No static PATs in CI**: [`.github/workflows/ci.yml`](.github/workflows/ci.yml) uses GitHub's ephemeral `${{ secrets.GITHUB_TOKEN }}` with least-privilege permissions (`contents: read`, and `packages: write` restricted to the `docker-build` job on `main`).
- **Non-root containers**: All service Dockerfiles create and run as an unprivileged `appuser` inside `node:26-alpine`.
- **Internal isolation**: Backend services (`product-service`, `order-service`) and admin tools (`argocd`, `prometheus-server`, `grafana`) are never published to host ports.

---

## 12. Troubleshooting

| Issue | Likely Cause | Fix |
|---|---|---|
| `dockerDesktopLinuxEngine` connection error | Docker Desktop is not running. | Launch Docker Desktop and wait for the engine to start. |
| `CustomResourceDefinition ... Too long (> 262144 bytes)` | Client-side `kubectl apply` used on Argo CD or Rollouts CRDs. | Use `kubectl apply --server-side --force-conflicts`. |
| `ingress-nginx-controller` pod stays `Pending` | Kind node lacks `ingress-ready=true` label. | Run `kubectl label node shopflow-cluster-control-plane ingress-ready=true --overwrite`. |
| `TLS handshake timeout` during initial image pulls | CPU spike while pulling multiple images on a single-node Kind cluster. | Wait 30–60s (`docker stats --no-stream`), then re-run verification. |
| `ImagePullBackOff` for `ghcr.io/...` tags | Tag not loaded into Kind or GHCR package is private. | Run `kind load docker-image <image>:<tag> --name shopflow-cluster` with `imagePullPolicy: IfNotPresent`. |
| `rollout/product-service` shows `Degraded` after a demo | Previous failed-canary demo intentionally aborted a release. | Run `.\scripts\reset-demo.ps1` to restore `v1.0.0` `Healthy`. |
