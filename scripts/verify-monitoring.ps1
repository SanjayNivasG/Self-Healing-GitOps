param(
    [string]$ClusterName = "shopflow-cluster",
    [string]$Namespace = "monitoring"
)

$ErrorActionPreference = "Continue"
$ProgressPreference = "SilentlyContinue"

function Refresh-Path {
    $machinePath = [Environment]::GetEnvironmentVariable("Path", "Machine")
    $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
    $env:Path = "$machinePath;$userPath"
}

Refresh-Path
$contextName = "kind-$ClusterName"
kubectl config use-context $contextName | Out-Null
if ($LASTEXITCODE -ne 0) {
    Write-Host "ERROR: kubectl context '$contextName' is not available." -ForegroundColor Red
    exit 1
}

$passed = 0
$failed = 0

Write-Host "=== Verifying Monitoring Stack ($Namespace) ===" -ForegroundColor Yellow

foreach ($dep in @("prometheus-server", "grafana")) {
    $ready = kubectl get deployment $dep -n $Namespace -o jsonpath="{.status.readyReplicas}" 2>$null
    if ($LASTEXITCODE -eq 0 -and [int]$ready -ge 1) {
        Write-Host "  PASS: deployment/$dep readyReplicas=$ready" -ForegroundColor Green
        $passed++
    }
    else {
        Write-Host "  FAIL: deployment/$dep not ready" -ForegroundColor Red
        $failed++
    }
}

Write-Host "Checking Prometheus targets & query API via temporary port-forward..." -ForegroundColor Cyan
$promPf = Start-Process kubectl -ArgumentList "port-forward -n $Namespace svc/prometheus-server 19090:9090" -PassThru -WindowStyle Hidden
$grafPf = Start-Process kubectl -ArgumentList "port-forward -n $Namespace svc/grafana 13005:3000" -PassThru -WindowStyle Hidden

try {
    Start-Sleep -Seconds 6

    try {
        $activeCount = 0
        $targetsResp = $null
        for ($i = 0; $i -lt 5; $i++) {
            $targetsResp = Invoke-RestMethod -Uri "http://127.0.0.1:19090/api/v1/targets" -TimeoutSec 5
            $activeCount = ($targetsResp.data.activeTargets | Where-Object { $_.health -eq "up" }).Count
            if ($activeCount -ge 1) { break }
            Start-Sleep -Seconds 2
        }
        if ($activeCount -ge 1) {
            Write-Host "  PASS: Prometheus has $activeCount healthy scrape target(s)" -ForegroundColor Green
            $passed++
        }
        else {
            Write-Host "  FAIL: Prometheus has 0 healthy targets" -ForegroundColor Red
            $failed++
        }

        $upQuery = Invoke-RestMethod -Uri "http://127.0.0.1:19090/api/v1/query?query=service_health_status" -TimeoutSec 5
        $seriesCount = $upQuery.data.result.Count
        if ($seriesCount -ge 1) {
            Write-Host "  PASS: Prometheus returned $seriesCount service_health_status series from ShopFlow" -ForegroundColor Green
            $passed++
        }
        else {
            Write-Host "  WARN: service_health_status has 0 series yet (ShopFlow GitOps pods may not be scraped yet)" -ForegroundColor Yellow
        }
    }
    catch {
        Write-Host "  FAIL: Prometheus API check failed - $($_.Exception.Message)" -ForegroundColor Red
        $failed++
    }

    try {
        $grafHealth = Invoke-RestMethod -Uri "http://127.0.0.1:13005/api/health" -TimeoutSec 5
        if ($grafHealth.database -eq "ok") {
            Write-Host "  PASS: Grafana API health ok (database=$($grafHealth.database))" -ForegroundColor Green
            $passed++
        }
        else {
            Write-Host "  FAIL: Grafana health unexpected" -ForegroundColor Red
            $failed++
        }

        $ds = Invoke-RestMethod -Uri "http://127.0.0.1:13005/api/datasources" -TimeoutSec 5
        if ($ds.Count -ge 1 -and $ds[0].name -eq "Prometheus") {
            Write-Host "  PASS: Grafana Prometheus datasource provisioned" -ForegroundColor Green
            $passed++
        }
        else {
            Write-Host "  FAIL: Grafana Prometheus datasource missing" -ForegroundColor Red
            $failed++
        }

        $dash = Invoke-RestMethod -Uri "http://127.0.0.1:13005/api/dashboards/uid/shopflow-canary-overview" -TimeoutSec 5
        if ($dash.dashboard.title -match "ShopFlow") {
            Write-Host "  PASS: Grafana ShopFlow Canary dashboard provisioned" -ForegroundColor Green
            $passed++
        }
        else {
            Write-Host "  FAIL: Grafana ShopFlow dashboard missing" -ForegroundColor Red
            $failed++
        }
    }
    catch {
        Write-Host "  FAIL: Grafana API check failed - $($_.Exception.Message)" -ForegroundColor Red
        $failed++
    }
}
finally {
    if ($promPf -and -not $promPf.HasExited) { Stop-Process -Id $promPf.Id -Force }
    if ($grafPf -and -not $grafPf.HasExited) { Stop-Process -Id $grafPf.Id -Force }
}

Write-Host "`nPassed: $passed | Failed: $failed" -ForegroundColor $(if ($failed -gt 0) { "Red" } else { "Green" })
if ($failed -gt 0) { exit 1 }
exit 0
