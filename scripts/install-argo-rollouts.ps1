param(
    [string]$ClusterName = "shopflow-cluster",
    [string]$Namespace = "argo-rollouts",
    [string]$RolloutsUrl = "https://github.com/argoproj/argo-rollouts/releases/latest/download/install.yaml",
    [string]$IngressNginxUrl = "https://raw.githubusercontent.com/kubernetes/ingress-nginx/main/deploy/static/provider/kind/deploy.yaml",
    [string]$PluginUrl = "https://github.com/argoproj/argo-rollouts/releases/latest/download/kubectl-argo-rollouts-windows-amd64"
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
if (-not (Get-Command kubectl -ErrorAction SilentlyContinue)) {
    Write-Host "ERROR: 'kubectl' is not installed or not in PATH." -ForegroundColor Red
    exit 1
}

$contextName = "kind-$ClusterName"
kubectl config use-context $contextName | Out-Null
if ($LASTEXITCODE -ne 0) {
    Write-Host "ERROR: kubectl context '$contextName' is not available." -ForegroundColor Red
    exit 1
}

Write-Host "=== 1. Labeling Kind node for ingress-nginx ===" -ForegroundColor Yellow
$nodeName = kubectl get nodes -o jsonpath="{.items[0].metadata.name}"
if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($nodeName)) {
    Write-Host "ERROR: Could not detect Kind node name." -ForegroundColor Red
    exit 1
}
kubectl label node $nodeName ingress-ready=true --overwrite | Out-Host
if ($LASTEXITCODE -ne 0) {
    Write-Host "ERROR: Failed to label node '$nodeName'." -ForegroundColor Red
    exit 1
}

Write-Host "=== 2. Installing ingress-nginx (Kind provider) ===" -ForegroundColor Yellow
kubectl apply -f $IngressNginxUrl | Out-Host
if ($LASTEXITCODE -ne 0) {
    Write-Host "ERROR: Failed to apply ingress-nginx manifest." -ForegroundColor Red
    exit 1
}

Write-Host "Waiting for ingress-nginx-controller..." -ForegroundColor Cyan
kubectl rollout status deployment/ingress-nginx-controller -n ingress-nginx --timeout=240s | Out-Host
if ($LASTEXITCODE -ne 0) {
    Write-Host "ERROR: ingress-nginx-controller failed to become ready." -ForegroundColor Red
    kubectl get pods -n ingress-nginx | Out-Host
    exit 1
}

Write-Host "=== 3. Installing Argo Rollouts controller ===" -ForegroundColor Yellow
kubectl create namespace $Namespace --dry-run=client -o yaml | kubectl apply -f - | Out-Host
kubectl apply -n $Namespace --server-side --force-conflicts -f $RolloutsUrl | Out-Host
if ($LASTEXITCODE -ne 0) {
    Write-Host "ERROR: Failed to install Argo Rollouts controller." -ForegroundColor Red
    exit 1
}

Write-Host "Waiting for argo-rollouts controller..." -ForegroundColor Cyan
kubectl rollout status deployment/argo-rollouts -n $Namespace --timeout=180s | Out-Host
if ($LASTEXITCODE -ne 0) {
    Write-Host "ERROR: argo-rollouts deployment failed to become ready." -ForegroundColor Red
    kubectl get pods -n $Namespace | Out-Host
    exit 1
}

Write-Host "=== 4. Installing kubectl-argo-rollouts plugin ===" -ForegroundColor Yellow
$pluginDir = Join-Path $env:LOCALAPPDATA "Microsoft\WinGet\Links"
if (-not (Test-Path $pluginDir)) {
    $pluginDir = Join-Path $env:USERPROFILE "bin"
    New-Item -ItemType Directory -Force -Path $pluginDir | Out-Null
}
$pluginPath = Join-Path $pluginDir "kubectl-argo-rollouts.exe"

if (-not (Test-Path $pluginPath)) {
    Write-Host "Downloading kubectl-argo-rollouts.exe to '$pluginPath'..." -ForegroundColor Cyan
    $ProgressPreference = "SilentlyContinue"
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Invoke-WebRequest -Uri $PluginUrl -OutFile $pluginPath -UseBasicParsing
    if (-not (Test-Path $pluginPath)) {
        Write-Host "ERROR: Failed to download kubectl-argo-rollouts plugin." -ForegroundColor Red
        exit 1
    }
}
else {
    Write-Host "kubectl-argo-rollouts plugin already exists at '$pluginPath'." -ForegroundColor Green
}

if (($env:Path -split ';') -notcontains $pluginDir) {
    $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
    if (($userPath -split ';') -notcontains $pluginDir) {
        [Environment]::SetEnvironmentVariable("Path", "$userPath;$pluginDir", "User")
    }
    $env:Path = "$env:Path;$pluginDir"
}

kubectl argo rollouts version | Out-Host
if ($LASTEXITCODE -ne 0) {
    Write-Host "ERROR: 'kubectl argo rollouts version' failed." -ForegroundColor Red
    exit 1
}

Write-Host "`ningress-nginx and Argo Rollouts installed successfully." -ForegroundColor Green
exit 0
