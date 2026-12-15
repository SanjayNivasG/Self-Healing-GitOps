param(
    [string]$ClusterName = "shopflow-cluster",
    [string]$Namespace = "argocd"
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

$passed = 0
$failed = 0

Write-Host "=== Verifying Argo CD in namespace '$Namespace' ===" -ForegroundColor Yellow

$deployments = @("argocd-redis", "argocd-repo-server", "argocd-server")
foreach ($dep in $deployments) {
    $ready = kubectl get deployment $dep -n $Namespace -o jsonpath="{.status.readyReplicas}" 2>$null
    if ($LASTEXITCODE -eq 0 -and [int]$ready -ge 1) {
        Write-Host "  PASS: deployment/$dep readyReplicas=$ready" -ForegroundColor Green
        $passed++
    }
    else {
        Write-Host "  FAIL: deployment/$dep not ready (readyReplicas='$ready')" -ForegroundColor Red
        $failed++
    }
}

$stsReady = kubectl get statefulset argocd-application-controller -n $Namespace -o jsonpath="{.status.readyReplicas}" 2>$null
if ($LASTEXITCODE -eq 0 -and [int]$stsReady -ge 1) {
    Write-Host "  PASS: statefulset/argocd-application-controller readyReplicas=$stsReady" -ForegroundColor Green
    $passed++
}
else {
    Write-Host "  FAIL: statefulset/argocd-application-controller not ready (readyReplicas='$stsReady')" -ForegroundColor Red
    $failed++
}

$svcPort = kubectl get service argocd-server -n $Namespace -o jsonpath="{.spec.ports[0].port}" 2>$null
if ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($svcPort)) {
    Write-Host "  PASS: service/argocd-server exists (ClusterIP service, port $svcPort)" -ForegroundColor Green
    $passed++
}
else {
    Write-Host "  FAIL: service/argocd-server missing" -ForegroundColor Red
    $failed++
}

kubectl get pods -n $Namespace | Out-Host
kubectl get applications -n $Namespace 2>$null | Out-Host

Write-Host "`nPassed: $passed | Failed: $failed" -ForegroundColor $(if ($failed -gt 0) { "Red" } else { "Green" })
if ($failed -gt 0) { exit 1 }
exit 0
