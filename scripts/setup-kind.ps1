param(
    [string]$ClusterName = "shopflow-cluster",
    [string]$ConfigPath = "kind/cluster-config.yaml"
)

$ErrorActionPreference = "Continue"

function Assert-Command {
    param([string]$Name, [string]$InstallHint)
    if (-not (Get-Command $Name -ErrorAction SilentlyContinue)) {
        $machinePath = [Environment]::GetEnvironmentVariable("Path", "Machine")
        $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
        $env:Path = "$machinePath;$userPath"
    }
    if (-not (Get-Command $Name -ErrorAction SilentlyContinue)) {
        Write-Host "ERROR: '$Name' is not installed or not in PATH. $InstallHint" -ForegroundColor Red
        exit 1
    }
}

Write-Host "=== Checking Prerequisites for Kind Setup ===" -ForegroundColor Yellow
Assert-Command -Name "docker" -InstallHint "Install Docker Desktop and start Docker Engine."
Assert-Command -Name "kind" -InstallHint "Install Kind (e.g. winget install Kubernetes.kind)."
Assert-Command -Name "kubectl" -InstallHint "Install kubectl (e.g. winget install Kubernetes.kubectl)."

Write-Host "Checking Docker Engine..." -ForegroundColor Cyan
docker info --format "Docker Server {{.ServerVersion}} (CPUs: {{.NCPU}}, Mem: {{.MemTotal}} bytes)" | Out-Host
if ($LASTEXITCODE -ne 0) {
    Write-Host "ERROR: Docker Engine is not reachable. Start Docker Desktop and try again." -ForegroundColor Red
    exit 1
}

if (-not (Test-Path $ConfigPath)) {
    Write-Host "ERROR: Kind cluster config not found at '$ConfigPath'." -ForegroundColor Red
    exit 1
}

$prevEap = $ErrorActionPreference
$ErrorActionPreference = "Continue"
$existingClusters = @(kind get clusters 2>$null)
$ErrorActionPreference = $prevEap
if ($existingClusters -contains $ClusterName) {
    Write-Host "Kind cluster '$ClusterName' already exists. Skipping creation to preserve existing state." -ForegroundColor Green
}
else {
    Write-Host "Creating Kind cluster '$ClusterName' using '$ConfigPath'..." -ForegroundColor Cyan
    kind create cluster --config $ConfigPath
    if ($LASTEXITCODE -ne 0) {
        Write-Host "ERROR: Failed to create Kind cluster '$ClusterName'." -ForegroundColor Red
        exit 1
    }
}

$contextName = "kind-$ClusterName"
kubectl config use-context $contextName | Out-Host
if ($LASTEXITCODE -ne 0) {
    Write-Host "ERROR: Failed to switch kubectl context to '$contextName'." -ForegroundColor Red
    exit 1
}

Write-Host "Waiting for Kubernetes node to become Ready..." -ForegroundColor Cyan
kubectl wait --for=condition=Ready node --all --timeout=120s | Out-Host
if ($LASTEXITCODE -ne 0) {
    Write-Host "ERROR: Kind node did not become Ready in time." -ForegroundColor Red
    exit 1
}

Write-Host "`nCluster Nodes:" -ForegroundColor Yellow
kubectl get nodes -o wide | Out-Host
exit 0
