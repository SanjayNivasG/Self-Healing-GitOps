# Phase 1 Setup & DevOps Learning Guide

This guide explains how to set up, run, test, and understand every DevOps building block used in **Phase 1** of ShopFlow.

---

## 1. Prerequisites

Verify that the following tools are installed on Windows 11 (PowerShell):

```powershell
node -v
npm -v
git --version
docker --version
docker compose version
```

Make sure **Docker Desktop** is running before executing any `docker` or `docker compose` commands.

---

## 2. Installing Dependencies Locally

Each microservice is completely independent and manages its own `package.json` and `package-lock.json`:

```powershell
npm --prefix services/product-service install
npm --prefix services/order-service install
npm --prefix services/api-gateway install
```

### Why `package-lock.json` Matters
- **What it does**: Locks the exact resolved version and integrity hash of Express and every transitive dependency.
- **Why we need it**: Ensures `npm ci --omit=dev` inside Docker produces identical, deterministic builds across your laptop, teammates' machines, and future CI pipelines.
- **What happens without it**: `npm ci` fails immediately with `npm error The npm ci command can only install with an existing package-lock.json`.

---

## 3. Understanding Every Docker & Compose Concept

### A. Docker Image vs. Docker Container
- **What they do**: A **Docker image** is an immutable, read-only blueprint containing Node.js (`node:26-alpine`), your app's `node_modules`, and `index.js`. A **Docker container** is a live running process created from that image.
- **Why we need them**: Eliminates *"it works on my machine"* drift by packaging the exact runtime (`node:26-alpine`) and dependencies together.
- **Real-world example**: An image is like a baked software installer / VM template; a container is the running instance when you launch it.

### B. Dockerfile Instructions Explained

Each service uses a hardened `Dockerfile` (example from `services/api-gateway/Dockerfile`):

```dockerfile
FROM node:26-alpine
WORKDIR /app
RUN addgroup -S appgroup && adduser -S appuser -G appgroup
COPY package.json package-lock.json ./
RUN npm ci --omit=dev && npm cache clean --force
COPY --chown=appuser:appgroup index.js ./
USER appuser
ENV NODE_ENV=production
ENV PORT=3000
EXPOSE 3000
CMD ["node", "index.js"]
```

1. **`FROM node:26-alpine`**:
   - Uses Alpine Linux (~5 MB base OS) with Node.js 26 instead of full Debian (~1 GB). Keeps images small and reduces attack surface.
2. **`WORKDIR /app`**:
   - Sets `/app` as the working directory for all subsequent instructions so paths stay clean and predictable.
3. **`RUN addgroup -S appgroup && adduser -S appuser -G appgroup` + `USER appuser`**:
   - **What it does**: Creates and switches to an unprivileged non-root Linux user.
   - **Why we need it**: Principle of least privilege. If an attacker exploits a bug in Express, running as `root` gives them root privileges inside the container.
   - **What happens without it**: The process runs as UID `0` (`root`), which violates container security best practices and fails Kubernetes Pod Security Standards in later phases.
4. **`COPY package.json package-lock.json ./` before `COPY index.js ./`**:
   - **What it does**: Takes advantage of **Docker layer caching**.
   - **How it works**: Docker caches each instruction layer. When you edit `index.js`, Docker reuses the cached `npm ci` layer instead of re-downloading Express from the internet on every build.
   - **What happens without it**: Every single code edit triggers a slow `npm ci` reinstall.
5. **`RUN npm ci --omit=dev && npm cache clean --force`**:
   - Installs exact lockfile dependencies, skips devDependencies, and removes npm's download cache to shrink image size.
6. **`.dockerignore`**:
   - **What it does**: Prevents local `node_modules/`, `.git/`, `.env`, and `test/` files from being sent to the Docker daemon during `docker build`.
   - **What happens without it**: Copying Windows/local `node_modules` slows down builds and risks native binary incompatibilities inside Alpine Linux; copying `.env` leaks local secrets into the image.

### C. Docker Compose Configuration (`docker-compose.yml`)

- **`build`**: Tells Compose which folder and `Dockerfile` builds each image.
- **`networks: shopflow-network` (`driver: bridge`)**:
  - Creates an isolated virtual network so containers reach each other by DNS name (`http://product-service:3001`).
- **`ports: "3000:3000"` vs `expose: "3001"`**:
  - Publishes only `api-gateway` to the Windows host while keeping `product-service` and `order-service` private inside `shopflow-network`.
- **`healthcheck`**:
  - Runs `node -e "fetch('http://127.0.0.1:3001/health')..."` inside the container every `10s`.
  - **What happens without it**: Docker only checks if the PID is alive, not whether Express is actually listening and serving HTTP `200`.
- **`depends_on` with `condition: service_healthy`**:
  - Forces `api-gateway` to wait until both `product-service` and `order-service` pass their health checks before starting.
  - **What happens without it**: `api-gateway` starts immediately while backends are still booting, causing initial requests to fail with `503`.
- **`restart: unless-stopped`**:
  - Automatically restarts a crashed container unless you manually stopped it with `docker compose stop` or `docker compose down`.
- **`deploy.resources.limits`**:
  - Caps CPU (`0.50` vCPU) and memory (`256M`) per container so a runaway service cannot starve your machine.

---

## 4. Running & Validating Phase 1

### Step 1: Run Node.js Syntax Checks and Unit Tests

```powershell
node --check services/product-service/index.js
node --check services/order-service/index.js
node --check services/api-gateway/index.js

npm --prefix services/product-service test
npm --prefix services/order-service test
npm --prefix services/api-gateway test
```

### Step 2: Validate Compose Configuration

```powershell
docker compose config
```

### Step 3: Build Images & Start Containers

```powershell
docker compose up --build -d
```

### Step 4: Inspect Container Health & Images

```powershell
docker compose ps
docker images
```

Wait until all three containers show `(healthy)` in `docker compose ps`.

### Step 5: Run PowerShell Integration Tests

```powershell
.\scripts\test-services.ps1
```

To also verify graceful `503` degradation when a backend container stops and recovers:

```powershell
.\scripts\test-services.ps1 -TestBackendFailure
```

### Step 6: Inspect Logs & Tear Down

```powershell
docker compose logs -f
docker compose down
```

---

## 5. Common Errors & Troubleshooting

| Error | Likely Cause | How to Fix |
|---|---|---|
| `failed to connect to the docker API ... dockerDesktopLinuxEngine` | Docker Desktop is not running. | Launch **Docker Desktop** and wait until the engine status shows **Running**. |
| `Bind for 0.0.0.0:3000 failed: port is already allocated` | Another process on Windows is using port `3000`. | Find the PID with `netstat -ano | findstr :3000` and stop that process. |
| `npm ci` fails during `docker build` | `package-lock.json` is missing or out of sync with `package.json`. | Run `npm --prefix services/<service> install` to regenerate `package-lock.json`. |
| Gateway returns `503 Service Unavailable` | Backend container is stopped, unhealthy, or wrong `PRODUCT_SERVICE_URL`/`ORDER_SERVICE_URL`. | Run `docker compose ps` and `docker compose logs product-service order-service`. |
| Container stuck in `unhealthy` state | Service crashed on startup or listening on `127.0.0.1` instead of `0.0.0.0` or wrong port. | Run `docker compose logs <service>` to inspect the exact startup error. |
