param(
    [string]$ClusterName = "shopflow-cluster",
    [string]$Namespace = "monitoring"
)

$ErrorActionPreference = "Continue"

function Refresh-Path {
    $machinePath = [Environment]::GetEnvironmentVariable("Path", "Machine")
    $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
    $env:Path = "$machinePath;$userPath"
}

if (-not (Get-Command kubectl -ErrorAction SilentlyContinue)) {
    Refresh-Path
}

$contextName = "kind-$ClusterName"
kubectl config use-context $contextName | Out-Null
if ($LASTEXITCODE -ne 0) {
    Write-Host "ERROR: kubectl context '$contextName' is not available." -ForegroundColor Red
    exit 1
}

Write-Host "=== Installing Prometheus & Grafana into namespace '$Namespace' ===" -ForegroundColor Yellow

kubectl apply -f monitoring/namespace.yaml | Out-Host
if ($LASTEXITCODE -ne 0) { exit 1 }

kubectl apply -f monitoring/prometheus/prometheus.yaml | Out-Host
if ($LASTEXITCODE -ne 0) { exit 1 }

kubectl create configmap grafana-shopflow-dashboard `
    --from-file=shopflow-canary-dashboard.json=monitoring/dashboards/shopflow-canary-dashboard.json `
    -n $Namespace --dry-run=client -o yaml | kubectl apply -f - | Out-Host
if ($LASTEXITCODE -ne 0) { exit 1 }

kubectl apply -f monitoring/grafana/grafana.yaml | Out-Host
if ($LASTEXITCODE -ne 0) { exit 1 }

Write-Host "Waiting for Prometheus and Grafana rollouts..." -ForegroundColor Cyan
kubectl rollout status deployment/prometheus-server -n $Namespace --timeout=180s | Out-Host
if ($LASTEXITCODE -ne 0) { exit 1 }

kubectl rollout status deployment/grafana -n $Namespace --timeout=180s | Out-Host
if ($LASTEXITCODE -ne 0) { exit 1 }

kubectl get pods,services -n $Namespace | Out-Host
Write-Host "`nMonitoring Stack Installed:" -ForegroundColor Green
Write-Host "  Prometheus URL (in-cluster): http://prometheus-server.monitoring.svc.cluster.local:9090"
Write-Host "  Prometheus UI (local):       kubectl port-forward -n monitoring svc/prometheus-server 9090:9090"
Write-Host "  Grafana UI (local):          kubectl port-forward -n monitoring svc/grafana 3005:3000"
exit 0
