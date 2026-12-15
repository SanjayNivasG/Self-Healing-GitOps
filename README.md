# ShopFlow — Self-Healing GitOps Platform

ShopFlow is a three-microservice Node.js e-commerce backend built to demonstrate automated canary deployments and metric-driven rollbacks on Kubernetes.

Instead of pushing new releases straight to 100% of users, changes pass through GitHub Actions CI, sync via Argo CD, shift traffic incrementally through `ingress-nginx` and Argo Rollouts (`20%` -> `50%` -> `100%`), and roll back automatically if Prometheus detects elevated 5xx errors or latency regressions.

## Architecture

```text
GitHub (main)
  ├── GitHub Actions CI ──► Runs unit tests, builds images, pushes sha- tags to GHCR
  └── Argo CD           ──► Reconciles gitops/shopflow/ into Kind cluster (shopflow ns)

Client (:30080)
  └──► api-gateway (:3000)
         ├──► order-service (:3002 ClusterIP)
         └──► ingress-nginx (:80)
                ├── 80% ──► product-service-stable (v1)
                └── 20% ──► product-service-canary (v2)
                                │
Prometheus (:9090) ◄────────────┴── /metrics (prom-client)
  ├──► Grafana (:3005 port-forward)
  └──► Argo Rollouts AnalysisRun (5xx < 5%, p95 < 500ms, metrics > 0)
         ├── Healthy  ──► Promote to 100%
         └── Degraded ──► Abort rollout & drain canary weight to 0%
```

See [gitops/shopflow/](file:///F:/Self-Healing-GitOps/gitops/shopflow/product-service/rollout.yaml) and [monitoring/](file:///F:/Self-Healing-GitOps/monitoring/prometheus/prometheus.yaml) for the Kubernetes, Rollout, and Prometheus configuration details.

## Services

| Service | Port | Exposure | Purpose |
|---|---|---|---|
| `api-gateway` | `3000` | Host `3000` (Compose) / `NodePort 30080` (Kind) | Entry point; routes `/products` and `/orders` with 3s timeouts and `503` fallback. |
| `product-service` | `3001` | Internal (`ClusterIP` / `shopflow-network`) | Serves product catalog JSON and supports controlled failure injection (`FAILURE_MODE`). |
| `order-service` | `3002` | Internal (`ClusterIP` / `shopflow-network`) | Serves sample order JSON. |

All services bind to `0.0.0.0`, handle `SIGTERM`/`SIGINT` graceful shutdown, and expose `/health`, `/health/live`, `/health/ready`, and `/metrics`.

## Repository Layout

```text
Self-Healing-GitOps/
├── .github/workflows/ci.yml      # Matrix tests, Docker Buildx builds, GHCR publish
├── argocd/applications/          # Argo CD Application manifest
├── gitops/shopflow/              # GitOps Rollout, Services, Ingress, AnalysisTemplate
├── k8s/                          # Baseline Kubernetes Deployments & Services
├── kind/cluster-config.yaml      # Single-node Kind cluster config (port 30080)
├── monitoring/                   # Prometheus, Grafana, and dashboard JSON
├── scripts/                      # Setup, verification, and canary demo scripts
├── services/                     # Node.js microservices, Dockerfiles, unit tests
└── docker-compose.yml            # Local Docker Compose stack
```

## Quick Start

### 1. Run Unit Tests & Docker Compose (Local)

```powershell
npm --prefix services/product-service test
npm --prefix services/order-service test
npm --prefix services/api-gateway test

docker compose up --build -d
.\scripts\test-services.ps1
```

Gateway is available at `http://localhost:3000`.

### 2. Deploy to Local Kubernetes (Kind)

```powershell
.\scripts\setup-kind.ps1
.\scripts\deploy-k8s.ps1
.\scripts\install-argocd.ps1
.\scripts\install-argo-rollouts.ps1
.\scripts\install-monitoring.ps1
```

Apply the GitOps manifests and register the Argo CD application:

```powershell
kubectl delete deployment product-service -n shopflow --ignore-not-found
kubectl delete service product-service -n shopflow --ignore-not-found
kubectl apply -R -f gitops/shopflow
kubectl apply -f argocd/applications/shopflow.yaml
```

Gateway is available at `http://localhost:30080`.

### 3. Run Canary & Self-Healing Demos

```powershell
.\scripts\demo-healthy-release.ps1    # Promotes v1.0.0 -> v1.1.0 (20% -> 50% -> 100%)
.\scripts\demo-failed-canary.ps1      # Injects HTTP 500s -> auto-aborts back to stable
.\scripts\demo-latency-canary.ps1     # Injects 1500ms delay -> auto-aborts on p95 > 500ms
.\scripts\reset-demo.ps1              # Restores clean v1.0.0 baseline
.\scripts\verify-final-project.ps1    # Runs full stack verification
```

## Accessing Dashboards Locally

```powershell
# Grafana (http://localhost:3005)
kubectl port-forward -n monitoring svc/grafana 3005:3000

# Prometheus (http://localhost:9090)
kubectl port-forward -n monitoring svc/prometheus-server 9090:9090

# Argo CD (https://localhost:8443, username: admin)
$b64 = kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}"
[System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($b64))
kubectl port-forward svc/argocd-server -n argocd 8443:443
```
