param(
    [string]$ClusterName = "shopflow-cluster",
    [string]$RolloutsNamespace = "argo-rollouts",
    [string]$AppNamespace = "shopflow"
)

$ErrorActionPreference = "Continue"

function Refresh-Path {
    $machinePath = [Environment]::GetEnvironmentVariable("Path", "Machine")
    $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
    $env:Path = "$machinePath;$userPath"
}

Refresh-Path
$pluginFallback = Join-Path $env:LOCALAPPDATA "Microsoft\WinGet\Links"
if ((Test-Path $pluginFallback) -and (($env:Path -split ';') -notcontains $pluginFallback)) {
    $env:Path = "$env:Path;$pluginFallback"
}

$contextName = "kind-$ClusterName"
kubectl config use-context $contextName | Out-Null
if ($LASTEXITCODE -ne 0) {
    Write-Host "ERROR: kubectl context '$contextName' is not available." -ForegroundColor Red
    exit 1
}

$passed = 0
$failed = 0

Write-Host "=== Verifying Argo Rollouts & ingress-nginx ===" -ForegroundColor Yellow

$arReady = kubectl get deployment argo-rollouts -n $RolloutsNamespace -o jsonpath="{.status.readyReplicas}" 2>$null
if ($LASTEXITCODE -eq 0 -and [int]$arReady -ge 1) {
    Write-Host "  PASS: deployment/argo-rollouts readyReplicas=$arReady" -ForegroundColor Green
    $passed++
}
else {
    Write-Host "  FAIL: deployment/argo-rollouts not ready" -ForegroundColor Red
    $failed++
}

$ingReady = kubectl get deployment ingress-nginx-controller -n ingress-nginx -o jsonpath="{.status.readyReplicas}" 2>$null
if ($LASTEXITCODE -eq 0 -and [int]$ingReady -ge 1) {
    Write-Host "  PASS: deployment/ingress-nginx-controller readyReplicas=$ingReady" -ForegroundColor Green
    $passed++
}
else {
    Write-Host "  FAIL: deployment/ingress-nginx-controller not ready" -ForegroundColor Red
    $failed++
}

kubectl argo rollouts version 2>$null | Out-Host
if ($LASTEXITCODE -eq 0) {
    Write-Host "  PASS: kubectl argo rollouts plugin works" -ForegroundColor Green
    $passed++
}
else {
    Write-Host "  FAIL: kubectl argo rollouts plugin not working" -ForegroundColor Red
    $failed++
}

kubectl get rollouts,analysistemplate,ingress -n $AppNamespace 2>$null | Out-Host

Write-Host "`nPassed: $passed | Failed: $failed" -ForegroundColor $(if ($failed -gt 0) { "Red" } else { "Green" })
if ($failed -gt 0) { exit 1 }
exit 0
