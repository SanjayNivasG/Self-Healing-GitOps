param(
    [string]$ClusterName = "shopflow-cluster",
    [string]$Namespace = "shopflow",
    [switch]$Build
)

$ErrorActionPreference = "Continue"

$images = @(
    "self-healing-gitops-api-gateway:latest",
    "self-healing-gitops-product-service:latest",
    "self-healing-gitops-order-service:latest"
)

function Assert-Command {
    param([string]$Name)
    if (-not (Get-Command $Name -ErrorAction SilentlyContinue)) {
        $machinePath = [Environment]::GetEnvironmentVariable("Path", "Machine")
        $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
        $env:Path = "$machinePath;$userPath"
    }
    if (-not (Get-Command $Name -ErrorAction SilentlyContinue)) {
        Write-Host "ERROR: '$Name' is not installed or not in PATH." -ForegroundColor Red
        exit 1
    }
}

Assert-Command -Name "docker"
Assert-Command -Name "kind"
Assert-Command -Name "kubectl"

$prevEap = $ErrorActionPreference
$ErrorActionPreference = "Continue"
$clusters = @(kind get clusters 2>$null)
$ErrorActionPreference = $prevEap
if (-not ($clusters -contains $ClusterName)) {
    Write-Host "ERROR: Kind cluster '$ClusterName' does not exist. Run .\scripts\setup-kind.ps1 first." -ForegroundColor Red
    exit 1
}

$contextName = "kind-$ClusterName"
kubectl config use-context $contextName | Out-Null
if ($LASTEXITCODE -ne 0) {
    Write-Host "ERROR: Could not switch to kubectl context '$contextName'." -ForegroundColor Red
    exit 1
}

$missingImage = $false
$prevEap = $ErrorActionPreference
$ErrorActionPreference = "Continue"
foreach ($img in $images) {
    docker image inspect $img *> $null
    if ($LASTEXITCODE -ne 0) {
        $missingImage = $true
        Write-Host "Image '$img' not found locally." -ForegroundColor Yellow
    }
}
$ErrorActionPreference = $prevEap

if ($Build -or $missingImage) {
    Write-Host "Building ShopFlow Docker images via docker compose build..." -ForegroundColor Cyan
    docker compose build | Out-Host
    if ($LASTEXITCODE -ne 0) {
        Write-Host "ERROR: docker compose build failed." -ForegroundColor Red
        exit 1
    }
}
else {
    Write-Host "Using existing local ShopFlow Docker images." -ForegroundColor Green
}

Write-Host "Loading Docker images into Kind cluster '$ClusterName'..." -ForegroundColor Cyan
foreach ($img in $images) {
    Write-Host "  Loading $img..."
    kind load docker-image $img --name $ClusterName | Out-Host
    if ($LASTEXITCODE -ne 0) {
        Write-Host "ERROR: Failed to load image '$img' into Kind." -ForegroundColor Red
        exit 1
    }
}

Write-Host "Applying Kubernetes manifests..." -ForegroundColor Cyan
$manifestPaths = @(
    "k8s/namespace.yaml",
    "k8s/product-service/deployment.yaml",
    "k8s/product-service/service.yaml",
    "k8s/order-service/deployment.yaml",
    "k8s/order-service/service.yaml",
    "k8s/api-gateway/deployment.yaml",
    "k8s/api-gateway/service.yaml"
)

foreach ($path in $manifestPaths) {
    if (-not (Test-Path $path)) {
        Write-Host "ERROR: Manifest '$path' not found." -ForegroundColor Red
        exit 1
    }
    kubectl apply -f $path | Out-Host
    if ($LASTEXITCODE -ne 0) {
        Write-Host "ERROR: Failed to apply '$path'." -ForegroundColor Red
        exit 1
    }
}

Write-Host "Waiting for deployments to become available..." -ForegroundColor Cyan
$deployments = @("product-service", "order-service", "api-gateway")
foreach ($dep in $deployments) {
    kubectl rollout status deployment/$dep -n $Namespace --timeout=120s | Out-Host
    if ($LASTEXITCODE -ne 0) {
        Write-Host "ERROR: Deployment '$dep' failed rollout." -ForegroundColor Red
        kubectl get pods -n $Namespace | Out-Host
        kubectl describe pods -n $Namespace -l app=$dep | Out-Host
        exit 1
    }
}

Write-Host "`n=== Kubernetes Resources ($Namespace) ===" -ForegroundColor Yellow
kubectl get namespaces | Out-Host
kubectl get deployments -n $Namespace -o wide | Out-Host
kubectl get pods -n $Namespace -o wide | Out-Host
kubectl get services -n $Namespace -o wide | Out-Host
exit 0
