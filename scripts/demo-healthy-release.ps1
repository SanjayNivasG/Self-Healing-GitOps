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

Write-Host "=== Demo: Healthy Canary Release & Automatic Promotion (v1.1.0) ===" -ForegroundColor Yellow

$initialPhase = kubectl get rollout product-service -n $Namespace -o jsonpath="{.status.phase}"
if ($initialPhase -ne "Healthy") {
    Write-Host "Resetting rollout to clean baseline first..." -ForegroundColor Cyan
    & "$PSScriptRoot\reset-demo.ps1" -Namespace $Namespace -GatewayUrl $GatewayUrl
    if ($LASTEXITCODE -ne 0) { exit 1 }
}

Write-Host "1. Starting continuous background traffic to $GatewayUrl/products..." -ForegroundColor Cyan
$trafficJob = Start-Job -ScriptBlock {
    param($url)
    $ProgressPreference = "SilentlyContinue"
    while ($true) {
        try { Invoke-WebRequest -Uri "$url/products" -UseBasicParsing -TimeoutSec 4 | Out-Null } catch {}
        Start-Sleep -Milliseconds 250
    }
} -ArgumentList $GatewayUrl

try {
    Start-Sleep -Seconds 6

    Write-Host "2. Triggering healthy canary release (v1.1.0, FAILURE_MODE=none)..." -ForegroundColor Cyan
    $patch = ConvertTo-Json -InputObject @(
        @{
            op = "replace"
            path = "/spec/template/spec/containers/0/image"
            value = "ghcr.io/sanjaynivasg/shopflow-product-service:v1.1.0"
        },
        @{
            op = "replace"
            path = "/spec/template/spec/containers/0/env"
            value = @(
                @{ name = "NODE_ENV"; value = "production" }
                @{ name = "APP_VERSION"; value = "v1.1" }
                @{ name = "PORT"; value = "3001" }
                @{ name = "HOST"; value = "0.0.0.0" }
                @{ name = "FAILURE_MODE"; value = "none" }
                @{ name = "FAILURE_RATE"; value = "0" }
                @{ name = "ARTIFICIAL_LATENCY_MS"; value = "0" }
            )
        }
    ) -Depth 10 -Compress

    $beforeHash = kubectl get rollout product-service -n $Namespace -o jsonpath="{.status.currentPodHash}"
    $patchFile = [System.IO.Path]::GetTempFileName()
    Set-Content -Path $patchFile -Value $patch -Encoding ASCII
    try {
        kubectl patch rollout product-service -n $Namespace --type=json --patch-file $patchFile | Out-Host
        if ($LASTEXITCODE -ne 0) { exit 1 }
    }
    finally {
        Remove-Item -Path $patchFile -Force -ErrorAction SilentlyContinue
    }

    Write-Host "3. Observing canary traffic weights, Prometheus AnalysisRun, and full promotion..." -ForegroundColor Cyan
    $deadline = (Get-Date).AddSeconds(300)
    $sawCanaryWeight = $false
    $promoted = $false

    while ((Get-Date) -lt $deadline) {
        $ro = kubectl get rollout product-service -n $Namespace -o json 2>$null | ConvertFrom-Json
        $phase = $ro.status.phase
        $stepIdx = $ro.status.currentStepIndex
        $weight = kubectl get ingress -n $Namespace -o jsonpath="{.items[?(@.metadata.annotations['nginx\.ingress\.kubernetes\.io/canary']=='true')].metadata.annotations['nginx\.ingress\.kubernetes\.io/canary-weight']}" 2>$null

        if (-not [string]::IsNullOrWhiteSpace($weight) -and [int]$weight -gt 0) {
            $sawCanaryWeight = $true
        }

        Write-Host ("  [Rollout] phase={0} step={1} canaryWeight={2}%" -f $phase, $stepIdx, $(if ($weight) { $weight } else { "0" }))

        if ($phase -eq "Degraded") {
            Write-Host "FAIL: Healthy canary unexpectedly degraded/aborted!" -ForegroundColor Red
            kubectl argo rollouts get rollout product-service -n $Namespace | Out-Host
            exit 1
        }
        if ($phase -eq "Healthy" -and $ro.status.stableRS -ne $beforeHash -and $ro.status.stableRS -eq $ro.status.currentPodHash) {
            $promoted = $true
            break
        }
        Start-Sleep -Seconds 8
    }

    if (-not $promoted) {
        Write-Host "FAIL: Healthy canary did not promote within timeout." -ForegroundColor Red
        kubectl argo rollouts get rollout product-service -n $Namespace | Out-Host
        exit 1
    }

    $prod = Invoke-RestMethod -Uri "$GatewayUrl/products" -TimeoutSec 5
    $ord = Invoke-RestMethod -Uri "$GatewayUrl/orders" -TimeoutSec 5
    if ($prod.version -ne "v1.1") {
        Write-Host "FAIL: Expected version 'v1.1' after promotion, got '$($prod.version)'" -ForegroundColor Red
        exit 1
    }

    Write-Host "`n=== PASS: Healthy Canary Release Promoted ===" -ForegroundColor Green
    Write-Host "  Saw ingress-nginx canary weight shifting: $sawCanaryWeight"
    Write-Host "  Active /products version: $($prod.version) (count=$($prod.count))"
    Write-Host "  Active /orders status:    HTTP 200 (count=$($ord.count))"
    exit 0
}
finally {
    if ($trafficJob) {
        Stop-Job -Job $trafficJob -ErrorAction SilentlyContinue
        Remove-Job -Job $trafficJob -Force -ErrorAction SilentlyContinue
    }
}
