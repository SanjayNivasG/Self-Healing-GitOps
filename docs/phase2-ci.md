# Phase 2: GitHub Actions CI Guide

This document explains how the Continuous Integration (CI) pipeline in [.github/workflows/ci.yml](file:///F:/Self-Healing-GitOps/.github/workflows/ci.yml) works, how it uses GitHub Container Registry (GHCR), and how to connect your local Git repository to GitHub.

---

## 1. How GitHub Actions CI Works

**Continuous Integration (CI)** automatically verifies every code change on a clean cloud runner before it can break production:

1. **Triggers**:
   - Runs automatically on every `push` to `main` and every `pull_request` targeting `main`.
2. **Job 1 — `test` (Matrix across all 3 microservices)**:
   - Runs in parallel for `api-gateway`, `product-service`, and `order-service` on `ubuntu-latest`.
   - Sets up **Node.js 26** with npm caching keyed to each service's `package-lock.json`.
   - Runs `npm ci` (strict deterministic install from `package-lock.json`).
   - Runs `node --check index.js` (syntax validation).
   - Runs `npm test` (`node --test test/*.test.js`).
   - If *any* service fails (`fail-fast: true`), the workflow fails immediately and blocks image builds.
3. **Job 2 — `docker-build` (`needs: test`, Matrix across all 3 microservices)**:
   - Runs only after all `test` jobs pass.
   - Uses `docker/setup-buildx-action@v3` and `docker/build-push-action@v6` with GitHub Actions layer caching (`type=gha`).
   - On **pull requests**: Builds and validates all three `Dockerfile`s without pushing (`push: false`).
   - On **pushes to `main`**: Logs in to `ghcr.io` using GitHub's built-in `GITHUB_TOKEN` (no manual Personal Access Token required!) and pushes tagged images:
     - `ghcr.io/<owner>/shopflow-api-gateway:sha-<commit>` & `:latest`
     - `ghcr.io/<owner>/shopflow-product-service:sha-<commit>` & `:latest`
     - `ghcr.io/<owner>/shopflow-order-service:sha-<commit>` & `:latest`

---

## 2. Security & Permissions Best Practices

- **Least-Privilege `GITHUB_TOKEN`**:
  - Top-level workflow permissions are restricted to `contents: read`.
  - Only the `docker-build` job elevates `packages: write` to push to GHCR.
- **No Static Secrets / PATs**:
  - Uses `${{ secrets.GITHUB_TOKEN }}` generated automatically per workflow run by GitHub.
  - Pull requests never execute `docker/login-action` or `push: true`, protecting the registry from untrusted PR builds.
- **No Manual Repo Settings Modified**:
  - Package visibility remains under your GitHub account/repository defaults unless you explicitly choose to adjust it later in GitHub Settings.

---

## 3. Connecting Your Local Repository to GitHub

Your local Git repository currently has **no remote configured** and is on branch `master`. When you are ready to run the CI pipeline on GitHub:

1. **Create an empty repository on GitHub** (e.g., `Self-Healing-GitOps`, without initializing a README/license since you already have files locally).
2. **Rename your branch to `main`** (to match the `main` trigger in `.github/workflows/ci.yml`):
   ```powershell
   git branch -M main
   ```
3. **Add your GitHub remote**:
   ```powershell
   git remote add origin https://github.com/<your-username>/Self-Healing-GitOps.git
   ```
4. **Stage, commit, and push**:
   ```powershell
   git status
   git add .
   git commit -m "Implement Phase 1 and Phase 2 (ShopFlow microservices, Docker, Kind K8s, CI)"
   git push -u origin main
   ```
5. Open your repository on GitHub → **Actions** tab to watch `ShopFlow CI` run!

---

## 4. Common CI Errors & Solutions

| Error | Cause | Solution |
|---|---|---|
| `npm ci` fails with lockfile mismatch | `package.json` was edited without updating `package-lock.json`. | Run `npm --prefix services/<service> install` locally and commit the updated `package-lock.json`. |
| `denied: permission_denied` pushing to `ghcr.io` | GitHub repository Actions settings restrict `GITHUB_TOKEN` to read-only. | In GitHub Repo → **Settings → Actions → General → Workflow permissions**, ensure **Read and write permissions** (or job-level `packages: write`) is allowed. |
| Workflow doesn't trigger after push | Local branch was pushed as `master` instead of `main`. | Run `git branch -M main` and `git push -u origin main`. |
