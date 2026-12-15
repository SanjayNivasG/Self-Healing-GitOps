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

Write-Host "=== Restoring ShopFlow Product Service to Healthy Stable Baseline (v1.0.0) ===" -ForegroundColor Yellow

$patch = ConvertTo-Json -InputObject @(
    @{
        op = "replace"
        path = "/spec/template/spec/containers/0/image"
        value = "ghcr.io/sanjaynivasg/shopflow-product-service:v1.0.0"
    },
    @{
        op = "replace"
        path = "/spec/template/spec/containers/0/env"
        value = @(
            @{ name = "NODE_ENV"; value = "production" }
            @{ name = "APP_VERSION"; value = "v1" }
            @{ name = "PORT"; value = "3001" }
            @{ name = "HOST"; value = "0.0.0.0" }
            @{ name = "FAILURE_MODE"; value = "none" }
            @{ name = "FAILURE_RATE"; value = "0" }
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

# If the rollout was previously Degraded on this revision or paused, retry/promote cleanly
$phase = kubectl get rollout product-service -n $Namespace -o jsonpath="{.status.phase}" 2>$null
if ($phase -eq "Paused") {
    kubectl argo rollouts promote product-service -n $Namespace --full | Out-Null
}

Write-Host "Waiting for product-service Rollout to become Healthy..." -ForegroundColor Cyan
$deadline = (Get-Date).AddSeconds(300)
$healthy = $false
while ((Get-Date) -lt $deadline) {
    $ro = kubectl get rollout product-service -n $Namespace -o json 2>$null | ConvertFrom-Json
    if ($ro.status.phase -eq "Paused") {
        Write-Host "  Promoting paused baseline step to finish reset..." -ForegroundColor Cyan
        kubectl argo rollouts promote product-service -n $Namespace --full | Out-Null
    }
    if ($ro.status.phase -eq "Healthy" -and $ro.status.stableRS -eq $ro.status.currentPodHash) {
        $healthy = $true
        break
    }
    Start-Sleep -Seconds 3
}

if (-not $healthy) {
    Write-Host "ERROR: product-service did not return to Healthy state within timeout." -ForegroundColor Red
    kubectl argo rollouts get rollout product-service -n $Namespace | Out-Host
    exit 1
}

$prod = Invoke-RestMethod -Uri "$GatewayUrl/products" -TimeoutSec 5
Write-Host "PASS: product-service restored cleanly (version=$($prod.version), count=$($prod.count))" -ForegroundColor Green
exit 0
