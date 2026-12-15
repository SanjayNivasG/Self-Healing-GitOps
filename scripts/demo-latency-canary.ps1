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

Write-Host "=== Demo Scenario B: High-Latency Canary & Automatic Rollback ===" -ForegroundColor Yellow

Write-Host "1. Ensuring stable baseline is healthy..." -ForegroundColor Cyan
$phase = kubectl get rollout product-service -n $Namespace -o jsonpath="{.status.phase}"
if ($phase -ne "Healthy") {
    & "$PSScriptRoot\reset-demo.ps1" -Namespace $Namespace -GatewayUrl $GatewayUrl
    if ($LASTEXITCODE -ne 0) { exit 1 }
}

Write-Host "2. Starting live load generator against $GatewayUrl/products..." -ForegroundColor Cyan
$trafficJob = Start-Job -ScriptBlock {
    param($url)
    $ProgressPreference = "SilentlyContinue"
    while ($true) {
        try { Invoke-WebRequest -Uri "$url/products" -UseBasicParsing -TimeoutSec 5 | Out-Null } catch {}
        Start-Sleep -Milliseconds 200
    }
} -ArgumentList $GatewayUrl

try {
    Start-Sleep -Seconds 6

    Write-Host "3. Deploying high-latency canary (v2.0.1-latency, FAILURE_MODE=latency, ARTIFICIAL_LATENCY_MS=1500)..." -ForegroundColor Cyan
    $patch = ConvertTo-Json -InputObject @(
        @{
            op = "replace"
            path = "/spec/template/spec/containers/0/image"
            value = "ghcr.io/sanjaynivasg/shopflow-product-service:v2.0.1-latency"
        },
        @{
            op = "replace"
            path = "/spec/template/spec/containers/0/env"
            value = @(
                @{ name = "NODE_ENV"; value = "production" }
                @{ name = "APP_VERSION"; value = "v2.0.1-latency" }
                @{ name = "PORT"; value = "3001" }
                @{ name = "HOST"; value = "0.0.0.0" }
                @{ name = "FAILURE_MODE"; value = "latency" }
                @{ name = "FAILURE_RATE"; value = "0" }
                @{ name = "ARTIFICIAL_LATENCY_MS"; value = "1500" }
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

    Write-Host "4. Waiting for Prometheus p95 latency AnalysisRun failure and automatic Rollout abort..." -ForegroundColor Cyan
    $deadline = (Get-Date).AddSeconds(300)
    $aborted = $false

    while ((Get-Date) -lt $deadline) {
        $ro = kubectl get rollout product-service -n $Namespace -o json 2>$null | ConvertFrom-Json
        $curPhase = $ro.status.phase
        $msg = $ro.status.message
        Write-Host ("  [Rollout] phase={0} msg={1}" -f $curPhase, $msg)

        if ($curPhase -eq "Degraded" -and $ro.status.abort -eq $true) {
            $aborted = $true
            break
        }
        Start-Sleep -Seconds 8
    }

    if (-not $aborted) {
        Write-Host "FAIL: High-latency canary was not automatically aborted!" -ForegroundColor Red
        kubectl argo rollouts get rollout product-service -n $Namespace | Out-Host
        exit 1
    }

    Write-Host "  PASS: Argo Rollouts automatically aborted high-latency canary!" -ForegroundColor Green
    kubectl get analysisrun -n $Namespace --sort-by=.metadata.creationTimestamp | Select-Object -Last 3 | Out-Host
    Start-Sleep -Seconds 5
}
finally {
    if ($trafficJob) {
        Stop-Job -Job $trafficJob -ErrorAction SilentlyContinue
        Remove-Job -Job $trafficJob -Force -ErrorAction SilentlyContinue
    }
}

Write-Host "5. Verifying fast, healthy stable /products responses..." -ForegroundColor Cyan
$sw = [System.Diagnostics.Stopwatch]::StartNew()
$prod = Invoke-RestMethod -Uri "$GatewayUrl/products" -TimeoutSec 5
$sw.Stop()

if ($prod.version -eq "v2.0.1-latency") {
    Write-Host "FAIL: Request routed to slow canary after abort!" -ForegroundColor Red
    exit 1
}

Write-Host "`n=== PASS: Scenario B (High-Latency Canary Auto-Rollback Verified) ===" -ForegroundColor Green
Write-Host "  Stable /products version serving: $($prod.version) (response time: $($sw.ElapsedMilliseconds)ms)"
exit 0
