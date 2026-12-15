param(
    [string]$ClusterName = "shopflow-cluster",
    [string]$Namespace = "shopflow",
    [string]$GatewayUrl = "http://localhost:30080"
)

$ErrorActionPreference = "Continue"
$ProgressPreference = "SilentlyContinue"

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

$overallFailed = $false

Write-Host "=====================================================" -ForegroundColor Yellow
Write-Host " ShopFlow Final Project End-to-End Verification" -ForegroundColor Yellow
Write-Host "=====================================================" -ForegroundColor Yellow

Write-Host "`n[1/6] Running Node.js unit tests across all 3 microservices..." -ForegroundColor Cyan
foreach ($svc in @("product-service", "order-service", "api-gateway")) {
    npm --prefix "services/$svc" test | Out-Host
    if ($LASTEXITCODE -ne 0) {
        Write-Host "  FAIL: $svc unit tests failed" -ForegroundColor Red
        $overallFailed = $true
    }
}

Write-Host "`n[2/6] Verifying Phase 1 Docker Compose stack..." -ForegroundColor Cyan
docker compose ps | Out-Host
& "$PSScriptRoot\test-services.ps1" -BaseUrl "http://localhost:3000"
if ($LASTEXITCODE -ne 0) {
    Write-Host "  FAIL: Phase 1 Docker Compose checks failed" -ForegroundColor Red
    $overallFailed = $true
}

Write-Host "`n[3/6] Verifying Argo CD..." -ForegroundColor Cyan
& "$PSScriptRoot\verify-argocd.ps1" -ClusterName $ClusterName
if ($LASTEXITCODE -ne 0) { $overallFailed = $true }

Write-Host "`n[4/6] Verifying Argo Rollouts & ingress-nginx..." -ForegroundColor Cyan
& "$PSScriptRoot\verify-argo-rollouts.ps1" -ClusterName $ClusterName
if ($LASTEXITCODE -ne 0) { $overallFailed = $true }

Write-Host "`n[5/6] Verifying Prometheus & Grafana monitoring..." -ForegroundColor Cyan
& "$PSScriptRoot\verify-monitoring.ps1" -ClusterName $ClusterName
if ($LASTEXITCODE -ne 0) { $overallFailed = $true }

Write-Host "`n[6/6] Verifying ShopFlow Rollout, Deployments, Services, and Gateway HTTP..." -ForegroundColor Cyan
$roPhase = kubectl get rollout product-service -n $Namespace -o jsonpath="{.status.phase}"
if ($roPhase -ne "Healthy") {
    Write-Host "  FAIL: rollout/product-service phase='$roPhase' (expected Healthy)" -ForegroundColor Red
    $overallFailed = $true
}
else {
    Write-Host "  PASS: rollout/product-service phase=Healthy" -ForegroundColor Green
}

foreach ($dep in @("api-gateway", "order-service")) {
    $ready = kubectl get deployment $dep -n $Namespace -o jsonpath="{.status.readyReplicas}"
    if ($ready -ne "1") {
        Write-Host "  FAIL: deployment/$dep readyReplicas='$ready'" -ForegroundColor Red
        $overallFailed = $true
    }
    else {
        Write-Host "  PASS: deployment/$dep readyReplicas=1" -ForegroundColor Green
    }
}

foreach ($ep in @("/", "/health", "/health/ready", "/products", "/orders", "/metrics")) {
    try {
        $resp = Invoke-WebRequest -Uri "$GatewayUrl$ep" -UseBasicParsing -TimeoutSec 5
        if ([int]$resp.StatusCode -eq 200) {
            Write-Host "  PASS: GET $GatewayUrl$ep -> HTTP 200" -ForegroundColor Green
        }
        else {
            Write-Host "  FAIL: GET $GatewayUrl$ep -> HTTP $($resp.StatusCode)" -ForegroundColor Red
            $overallFailed = $true
        }
    }
    catch {
        Write-Host "  FAIL: GET $GatewayUrl$ep error - $($_.Exception.Message)" -ForegroundColor Red
        $overallFailed = $true
    }
}

Write-Host "`n=====================================================" -ForegroundColor Yellow
if ($overallFailed) {
    Write-Host " FINAL VERIFICATION: FAILED" -ForegroundColor Red
    exit 1
}
Write-Host " FINAL VERIFICATION: ALL CHECKS PASSED" -ForegroundColor Green
exit 0
