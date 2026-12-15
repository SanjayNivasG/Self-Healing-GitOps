param(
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

Write-Host "=== Demo Scenario A: Faulty HTTP 500 Canary & Automatic Rollback ===" -ForegroundColor Yellow

Write-Host "1. Ensuring stable version is healthy..." -ForegroundColor Cyan
$phase = kubectl get rollout product-service -n $Namespace -o jsonpath="{.status.phase}"
if ($phase -ne "Healthy") {
    & "$PSScriptRoot\reset-demo.ps1" -Namespace $Namespace -GatewayUrl $GatewayUrl
    if ($LASTEXITCODE -ne 0) { exit 1 }
}

$baselineProd = Invoke-RestMethod -Uri "$GatewayUrl/products" -TimeoutSec 5
$stableBefore = $baselineProd.version
Write-Host "  PASS: Stable /products healthy (version=$stableBefore)" -ForegroundColor Green

Write-Host "2. Verifying Prometheus is collecting metrics..." -ForegroundColor Cyan
$promPf = Start-Process kubectl -ArgumentList "port-forward -n monitoring svc/prometheus-server 19091:9090" -PassThru -WindowStyle Hidden
try {
    Start-Sleep -Seconds 3
    $q = Invoke-RestMethod -Uri "http://127.0.0.1:19091/api/v1/query?query=service_health_status%7Bservice%3D%22product-service%22%7D" -TimeoutSec 5
    if ($q.data.result.Count -lt 1) {
        Write-Host "FAIL: Prometheus has no product-service metrics!" -ForegroundColor Red
        exit 1
    }
    Write-Host "  PASS: Prometheus has $($q.data.result.Count) product-service health metric series" -ForegroundColor Green
}
finally {
    if ($promPf -and -not $promPf.HasExited) { Stop-Process -Id $promPf.Id -Force }
}

Write-Host "3. Starting live load generator against $GatewayUrl/products..." -ForegroundColor Cyan
$trafficJob = Start-Job -ScriptBlock {
    param($url)
    $ProgressPreference = "SilentlyContinue"
    while ($true) {
        try { Invoke-WebRequest -Uri "$url/products" -UseBasicParsing -TimeoutSec 4 | Out-Null } catch {}
        Start-Sleep -Milliseconds 200
    }
} -ArgumentList $GatewayUrl

try {
    Start-Sleep -Seconds 6

    Write-Host "4. Deploying faulty canary (v2.0.0-faulty, FAILURE_MODE=error, FAILURE_RATE=1)..." -ForegroundColor Cyan
    $patch = ConvertTo-Json -InputObject @(
        @{
            op = "replace"
            path = "/spec/template/spec/containers/0/image"
            value = "ghcr.io/sanjaynivasg/shopflow-product-service:v2.0.0-faulty"
        },
        @{
            op = "replace"
            path = "/spec/template/spec/containers/0/env"
            value = @(
                @{ name = "NODE_ENV"; value = "production" }
                @{ name = "APP_VERSION"; value = "v2.0.0-faulty" }
                @{ name = "PORT"; value = "3001" }
                @{ name = "HOST"; value = "0.0.0.0" }
                @{ name = "FAILURE_MODE"; value = "error" }
                @{ name = "FAILURE_RATE"; value = "1" }
                @{ name = "ARTIFICIAL_LATENCY_MS"; value = "0" }
            )
        }
    ) -Depth 10 -Compress

    $patchFile = [System.IO.Path]::GetTempFileName()
    Set-Content -Path $patchFile -Value $patch -Encoding ASCII
    try {
        kubectl patch rollout product-service -n $Namespace --type=json --patch-file $patchFile | Out-Host
        if ($LASTEXITCODE -ne 0) { exit 1 }
    }
    finally {
        Remove-Item -Path $patchFile -Force -ErrorAction SilentlyContinue
    }

    Write-Host "5. Waiting for Prometheus AnalysisRun failure and automatic Rollout abort..." -ForegroundColor Cyan
    $deadline = (Get-Date).AddSeconds(300)
    $aborted = $false

    while ((Get-Date) -lt $deadline) {
        $ro = kubectl get rollout product-service -n $Namespace -o json 2>$null | ConvertFrom-Json
        $curPhase = $ro.status.phase
        $msg = $ro.status.message
        $weight = kubectl get ingress -n $Namespace -o jsonpath="{.items[?(@.metadata.annotations['nginx\.ingress\.kubernetes\.io/canary']=='true')].metadata.annotations['nginx\.ingress\.kubernetes\.io/canary-weight']}" 2>$null

        Write-Host ("  [Rollout] phase={0} canaryWeight={1}% msg={2}" -f $curPhase, $(if ($weight) { $weight } else { "0" }), $msg)

        if ($curPhase -eq "Degraded" -and $ro.status.abort -eq $true) {
            $aborted = $true
            break
        }
        Start-Sleep -Seconds 8
    }

    if (-not $aborted) {
        Write-Host "FAIL: Rollout was not automatically aborted within timeout!" -ForegroundColor Red
        kubectl argo rollouts get rollout product-service -n $Namespace | Out-Host
        exit 1
    }

    Write-Host "  PASS: Argo Rollouts automatically aborted faulty canary!" -ForegroundColor Green
    kubectl get analysisrun -n $Namespace --sort-by=.metadata.creationTimestamp | Select-Object -Last 3 | Out-Host

    # Allow canary ingress weight reset / pod scale-down to settle
    Start-Sleep -Seconds 5
    $finalWeight = kubectl get ingress -n $Namespace -o jsonpath="{.items[?(@.metadata.annotations['nginx\.ingress\.kubernetes\.io/canary']=='true')].metadata.annotations['nginx\.ingress\.kubernetes\.io/canary-weight']}" 2>$null
    if ([string]::IsNullOrWhiteSpace($finalWeight) -or [int]$finalWeight -eq 0) {
        Write-Host "  PASS: Canary traffic weight reset to 0%" -ForegroundColor Green
    }
    else {
        Write-Host "FAIL: Expected canary weight 0 after abort, got '$finalWeight'" -ForegroundColor Red
        exit 1
    }
}
finally {
    if ($trafficJob) {
        Stop-Job -Job $trafficJob -ErrorAction SilentlyContinue
        Remove-Job -Job $trafficJob -Force -ErrorAction SilentlyContinue
    }
}

Write-Host "6. Verifying stable ShopFlow endpoints continue serving healthy HTTP 200 responses..." -ForegroundColor Cyan
for ($i = 1; $i -le 5; $i++) {
    $prod = Invoke-RestMethod -Uri "$GatewayUrl/products" -TimeoutSec 5
    if ($prod.version -eq "v2.0.0-faulty") {
        Write-Host "FAIL: Request $i hit faulty canary after abort!" -ForegroundColor Red
        exit 1
    }
}
$ord = Invoke-RestMethod -Uri "$GatewayUrl/orders" -TimeoutSec 5
$ready = Invoke-RestMethod -Uri "$GatewayUrl/health/ready" -TimeoutSec 5

Write-Host "`n=== PASS: Scenario A (HTTP 500 Canary Auto-Rollback Verified) ===" -ForegroundColor Green
Write-Host "  Stable /products version serving: $($prod.version)"
Write-Host "  Order service /orders count:      $($ord.count)"
Write-Host "  Gateway readiness status:         $($ready.status)"
exit 0
