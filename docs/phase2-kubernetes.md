# Phase 2: Kubernetes & Kind Deployment Guide

This guide explains how **ShopFlow** runs on a local **Kubernetes** cluster using **Kind** (Kubernetes IN Docker), how pods communicate, how health probes work, and how to deploy, verify, and troubleshoot everything.

---

## 1. What Is Kubernetes & Why Do We Use It Here?

**Docker Compose** (Phase 1) runs containers on a single host—great for local development, but it cannot automatically schedule containers across machines, perform zero-downtime rolling updates, or support GitOps controllers and automated canary rollbacks.

**Kubernetes (K8s)** is a container orchestrator that manages the lifecycle of containers declaratively:
- You write YAML files describing your **desired state** (e.g., *"keep 1 healthy `api-gateway` pod running"*).
- Kubernetes control-plane controllers continuously compare **actual state** vs. **desired state** and heal discrepancies automatically (restarting crashed containers, routing traffic only to ready pods, etc.).
- In later phases, Kubernetes enables GitOps (Argo CD) and automated canary rollbacks—Phase 2 builds the core Kubernetes foundation.

---

## 2. Kind Architecture (Kubernetes IN Docker)

**Kind** runs an entire Kubernetes cluster *inside Docker containers* on your laptop instead of spinning up heavy virtual machines.

- In [kind/cluster-config.yaml](file:///F:/Self-Healing-GitOps/kind/cluster-config.yaml), we define a lightweight **single-node** cluster (`role: control-plane`) named `shopflow-cluster` so it fits comfortably within ~3.7 GiB Docker Desktop memory.
- Inside that single Docker container (`shopflow-cluster-control-plane`), Kubernetes runs `kube-apiserver`, `etcd`, `kube-scheduler`, `kube-controller-manager`, `kubelet`, `CoreDNS`, and `containerd` (which runs your ShopFlow pods).
- **`extraPortMappings`**: Maps host port `30080` on Windows directly to container port `30080` inside the Kind node container so our `NodePort` Service (`30080`) is reachable at `http://localhost:30080` without conflicting with Phase 1 Docker Compose on port `3000`.
- **`kind load docker-image`**: Because Kind runs its own isolated `containerd` runtime inside the cluster node, it cannot automatically see images in your Windows Docker Engine unless we load them (`kind load docker-image ...`) and set `imagePullPolicy: IfNotPresent`.

---

## 3. Kubernetes Objects Used in Phase 2

All ShopFlow resources live inside a dedicated **Namespace** (`shopflow`) defined in [k8s/namespace.yaml](file:///F:/Self-Healing-GitOps/k8s/namespace.yaml) to isolate application workloads from `kube-system`.

| Manifest | Kind | Purpose |
|---|---|---|
| [k8s/namespace.yaml](file:///F:/Self-Healing-GitOps/k8s/namespace.yaml) | `Namespace` | Logical boundary named `shopflow`. |
| [k8s/product-service/deployment.yaml](file:///F:/Self-Healing-GitOps/k8s/product-service/deployment.yaml) | `Deployment` | Manages `product-service` pod (`:3001`), env vars, resource limits, and health probes. |
| [k8s/product-service/service.yaml](file:///F:/Self-Healing-GitOps/k8s/product-service/service.yaml) | `Service` (`ClusterIP`) | Stable internal DNS (`product-service:3001`) inside the cluster. |
| [k8s/order-service/deployment.yaml](file:///F:/Self-Healing-GitOps/k8s/order-service/deployment.yaml) | `Deployment` | Manages `order-service` pod (`:3002`), env vars, resource limits, and health probes. |
| [k8s/order-service/service.yaml](file:///F:/Self-Healing-GitOps/k8s/order-service/service.yaml) | `Service` (`ClusterIP`) | Stable internal DNS (`order-service:3002`) inside the cluster. |
| [k8s/api-gateway/deployment.yaml](file:///F:/Self-Healing-GitOps/k8s/api-gateway/deployment.yaml) | `Deployment` | Manages `api-gateway` pod (`:3000`), points to internal Services, and enforces probes. |
| [k8s/api-gateway/service.yaml](file:///F:/Self-Healing-GitOps/k8s/api-gateway/service.yaml) | `Service` (`NodePort`) | Exposes `api-gateway` internally on `:3000` and on the Kind node port `30080`. |

### Deployments vs. Services
- **Deployment**: Ensures the desired number of pod replicas (`replicas: 1`) are running, handles rolling updates, and replaces failed pods (`restartPolicy: Always`).
- **Service**: Pods are ephemeral—every time a pod restarts, Kubernetes assigns it a **new IP address**. A `Service` matches pods using `selector` labels (`app: product-service`) and provides a **stable virtual IP and DNS name**.
  - **`ClusterIP`** (default): Reachable *only* inside the Kubernetes cluster (`product-service`, `order-service`).
  - **`NodePort`**: Opens a static port (`30080`) on the cluster node (`api-gateway`), forwarded by Kind to `http://localhost:30080`.

---

## 4. How Containers Communicate Inside Kubernetes

1. **CoreDNS** automatically creates DNS records for every Service in the cluster:
   - Short name inside the same `shopflow` namespace: `http://product-service:3001` and `http://order-service:3002`.
   - Fully qualified domain name (FQDN) across namespaces: `http://product-service.shopflow.svc.cluster.local:3001`.
2. When `api-gateway` calls `http://product-service:3001/products`, CoreDNS resolves `product-service` to the `ClusterIP` of the `product-service` Service, and `kube-proxy` routes the TCP connection to a **Ready** `product-service` pod.

---

## 5. Liveness vs. Readiness Probes

| Probe | Endpoint | What Kubernetes Does When It Fails | Why Both Matter |
|---|---|---|---|
| **Liveness Probe** (`livenessProbe`) | `/health/live` | **Restarts the container** (via `kubelet`). | Recovers a wedged/deadlocked Node.js process. |
| **Readiness Probe** (`readinessProbe`) | `/health/ready` | **Removes the pod from Service endpoints** (stops sending traffic, does *not* restart it). | Prevents users from hitting a pod that is still booting or whose downstream backends are down. |

### Probe Parameters Configured
- `initialDelaySeconds`: Gives Node.js time to boot before the first probe (`5s` readiness, `10s` liveness).
- `periodSeconds`: How often kubelet probes (`5s` readiness, `10s` liveness).
- `timeoutSeconds`: Max wait per HTTP check (`3s`–`4s`).
- `failureThreshold`: Consecutive failures before acting (`3` for liveness/backend readiness, `6` for gateway readiness so it waits smoothly for backends during startup).

---

## 6. Deployment & Verification Workflow

### Automated Scripts (Recommended)

```powershell
# 1. Create the single-node Kind cluster (idempotent)
.\scripts\setup-kind.ps1

# 2. Load local Docker images into Kind, apply manifests, and wait for rollout
.\scripts\deploy-k8s.ps1

# 3. Verify Deployments, Services, and all HTTP endpoints
.\scripts\verify-k8s.ps1
```

### Manual Commands

```powershell
# Inspect cluster and resources
kubectl get nodes
kubectl get namespaces
kubectl get pods -n shopflow
kubectl get deployments -n shopflow
kubectl get services -n shopflow
```

### Optional: Accessing via `kubectl port-forward`
Because `api-gateway` uses `NodePort: 30080` mapped in Kind, `http://localhost:30080` works automatically without background processes.

If you ever want to forward a different local port (for example `8080`, or `3000` when Docker Compose is stopped):

```powershell
# Start port-forward (runs in foreground; press Ctrl+C to stop)
kubectl port-forward -n shopflow svc/api-gateway 8080:3000
```

To stop a backgrounded `port-forward`, press `Ctrl+C` in its terminal or stop its `kubectl` job/process.

---

## 7. Common Errors & Solutions

| Symptom | Cause | Fix |
|---|---|---|
| `ErrImagePull` or `ImagePullBackOff` | Images were not loaded into Kind, or `imagePullPolicy` defaulted to `Always`. | Run `kind load docker-image self-healing-gitops-api-gateway:latest --name shopflow-cluster` (and same for `product-service` / `order-service`), and keep `imagePullPolicy: IfNotPresent`. |
| `api-gateway` pod stays `0/1 Running` (`NotReady`) | `product-service` or `order-service` is not Ready yet, so `/health/ready` returns `503`. | Check `kubectl get pods -n shopflow` and `kubectl logs -n shopflow -l app=product-service`. |
| `CrashLoopBackOff` | Container process exited repeatedly or liveness probe failed 3 times. | Inspect logs with `kubectl logs -n shopflow <pod-name> --previous` and events with `kubectl describe pod -n shopflow <pod-name>`. |
| `port is already allocated` when creating Kind cluster | Another service is already listening on host port `30080`. | Check `netstat -ano | findstr :30080` or adjust `hostPort` in `kind/cluster-config.yaml`. |
| `Pending` pod (`Insufficient memory/cpu`) | Pod resource requests exceed node capacity. | Check `kubectl describe pod -n shopflow <pod>` and verify Docker Desktop has enough RAM allocated. |
