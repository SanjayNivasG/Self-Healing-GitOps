param(
    [string]$ClusterName = "shopflow-cluster",
    [string]$Namespace = "argocd",
    [string]$ManifestUrl = "https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml"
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

Write-Host "=== Installing Argo CD into namespace '$Namespace' ===" -ForegroundColor Yellow
kubectl create namespace $Namespace --dry-run=client -o yaml | kubectl apply -f - | Out-Host
if ($LASTEXITCODE -ne 0) {
    Write-Host "ERROR: Failed to ensure namespace '$Namespace'." -ForegroundColor Red
    exit 1
}

Write-Host "Applying Argo CD stable manifest (server-side apply)..." -ForegroundColor Cyan
kubectl apply -n $Namespace --server-side --force-conflicts -f $ManifestUrl | Out-Host
if ($LASTEXITCODE -ne 0) {
    Write-Host "ERROR: Failed to apply Argo CD manifests." -ForegroundColor Red
    exit 1
}

Write-Host "Waiting for Argo CD core deployments and StatefulSet..." -ForegroundColor Cyan
$deployments = @(
    "argocd-redis",
    "argocd-repo-server",
    "argocd-server",
    "argocd-dex-server",
    "argocd-applicationset-controller",
    "argocd-notifications-controller"
)
foreach ($dep in $deployments) {
    kubectl rollout status deployment/$dep -n $Namespace --timeout=240s | Out-Host
    if ($LASTEXITCODE -ne 0) {
        Write-Host "ERROR: Deployment '$dep' failed to become ready." -ForegroundColor Red
        kubectl get pods -n $Namespace | Out-Host
        exit 1
    }
}

kubectl rollout status statefulset/argocd-application-controller -n $Namespace --timeout=240s | Out-Host
if ($LASTEXITCODE -ne 0) {
    Write-Host "ERROR: StatefulSet 'argocd-application-controller' failed to become ready." -ForegroundColor Red
    kubectl get pods -n $Namespace | Out-Host
    exit 1
}

Write-Host "`nArgo CD Pods:" -ForegroundColor Yellow
kubectl get pods -n $Namespace | Out-Host

$encodedPwd = kubectl -n $Namespace get secret argocd-initial-admin-secret -o jsonpath="{.data.password}" 2>$null
if ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($encodedPwd)) {
    $decodedPwd = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($encodedPwd))
    Write-Host "`nArgo CD Dashboard Access:" -ForegroundColor Green
    Write-Host "  1. Run: kubectl port-forward svc/argocd-server -n $Namespace 8443:443"
    Write-Host "  2. Open: https://localhost:8443"
    Write-Host "  3. Username: admin"
    Write-Host "  4. Initial Password retrieved via argocd-initial-admin-secret (length $($decodedPwd.Length) chars)"
}
exit 0
