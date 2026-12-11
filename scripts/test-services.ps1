param(
    [string]$BaseUrl = "http://localhost:3000",
    [switch]$TestBackendFailure
)

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"

$script:Passed = 0
$script:Failed = 0

function Invoke-HttpCheck {
    param(
        [string]$Name,
        [string]$Url,
        [int]$ExpectedStatus,
        [scriptblock]$AssertBody
    )

    Write-Host "Running check: $Name ($Url)" -ForegroundColor Cyan
    $statusCode = 0
    $rawBody = ""

    try {
        $response = Invoke-WebRequest -Uri $Url -Method Get -TimeoutSec 5 -UseBasicParsing
        $statusCode = [int]$response.StatusCode
        $rawBody = $response.Content
    }
    catch {
        if ($_.Exception.Response) {
            $statusCode = [int]$_.Exception.Response.StatusCode
            if ($_.ErrorDetails -and $_.ErrorDetails.Message) {
                $rawBody = $_.ErrorDetails.Message
            }
            else {
                $stream = $_.Exception.Response.GetResponseStream()
                if ($stream) {
                    $reader = New-Object System.IO.StreamReader($stream)
                    $rawBody = $reader.ReadToEnd()
                    $reader.Close()
                }
            }
        }
        else {
            Write-Host "  FAIL: Request error - $($_.Exception.Message)" -ForegroundColor Red
            $script:Failed++
            return
        }
    }

    if ($statusCode -ne $ExpectedStatus) {
        Write-Host "  FAIL: Expected HTTP $ExpectedStatus, got HTTP $statusCode. Body: $rawBody" -ForegroundColor Red
        $script:Failed++
        return
    }

    try {
        $json = $rawBody | ConvertFrom-Json
        if ($AssertBody) {
            & $AssertBody $json
        }
        Write-Host "  PASS (HTTP $statusCode)" -ForegroundColor Green
        $script:Passed++
    }
    catch {
        Write-Host "  FAIL: Assertion error - $($_.Exception.Message)" -ForegroundColor Red
        $script:Failed++
    }
}

Write-Host "=== ShopFlow Phase 1 Integration Tests ===" -ForegroundColor Yellow
Write-Host "Target Gateway: $BaseUrl`n"

Invoke-HttpCheck -Name "API Gateway Root" -Url "$BaseUrl/" -ExpectedStatus 200 -AssertBody {
    param($json)
    if ($json.application -ne "ShopFlow") { throw "Expected application 'ShopFlow', got '$($json.application)'" }
    if ($json.service -ne "api-gateway") { throw "Expected service 'api-gateway'" }
}

Invoke-HttpCheck -Name "API Gateway Health" -Url "$BaseUrl/health" -ExpectedStatus 200 -AssertBody {
    param($json)
    if ($json.status -ne "ok") { throw "Expected status 'ok', got '$($json.status)'" }
    if ($json.service -ne "api-gateway") { throw "Expected service 'api-gateway'" }
}

Invoke-HttpCheck -Name "API Gateway Readiness" -Url "$BaseUrl/health/ready" -ExpectedStatus 200 -AssertBody {
    param($json)
    if ($json.status -ne "ready") { throw "Expected status 'ready', got '$($json.status)'" }
    if ($json.dependencies.'product-service' -ne "ok") { throw "product-service dependency not ok" }
    if ($json.dependencies.'order-service' -ne "ok") { throw "order-service dependency not ok" }
}

Invoke-HttpCheck -Name "Gateway -> Product Service (/products)" -Url "$BaseUrl/products" -ExpectedStatus 200 -AssertBody {
    param($json)
    if ($json.gateway -ne "api-gateway") { throw "Expected gateway 'api-gateway'" }
    if ($json.service -ne "product-service") { throw "Expected service 'product-service'" }
    if (-not $json.products -or $json.products.Count -lt 1) { throw "Expected non-empty products array" }
    $first = $json.products[0]
    if (-not $first.id -or -not $first.name -or $null -eq $first.price -or -not $first.category) {
        throw "Product item missing required fields (id, name, price, category)"
    }
}

Invoke-HttpCheck -Name "Gateway -> Order Service (/orders)" -Url "$BaseUrl/orders" -ExpectedStatus 200 -AssertBody {
    param($json)
    if ($json.gateway -ne "api-gateway") { throw "Expected gateway 'api-gateway'" }
    if ($json.service -ne "order-service") { throw "Expected service 'order-service'" }
    if (-not $json.orders -or $json.orders.Count -lt 1) { throw "Expected non-empty orders array" }
    $first = $json.orders[0]
    if (-not $first.id -or -not $first.product -or $null -eq $first.quantity -or -not $first.status) {
        throw "Order item missing required fields (id, product, quantity, status)"
    }
}

Invoke-HttpCheck -Name "Invalid Route Handling (404)" -Url "$BaseUrl/nonexistent-endpoint" -ExpectedStatus 404 -AssertBody {
    param($json)
    if ($json.error -ne "Not Found") { throw "Expected error 'Not Found'" }
}

if ($TestBackendFailure) {
    Write-Host "`n--- Testing Backend Unavailable Scenario ---" -ForegroundColor Yellow
    Write-Host "Stopping product-service container temporarily..."
    docker compose stop product-service | Out-Null

    Invoke-HttpCheck -Name "Gateway returns 503 when product-service is stopped" -Url "$BaseUrl/products" -ExpectedStatus 503 -AssertBody {
        param($json)
        if ($json.error -ne "Service Unavailable") { throw "Expected error 'Service Unavailable'" }
        if ($json.dependency -ne "product-service") { throw "Expected dependency 'product-service'" }
    }

    Write-Host "Starting product-service container again..."
    docker compose start product-service | Out-Null

    $deadline = (Get-Date).AddSeconds(30)
    $recovered = $false
    while ((Get-Date) -lt $deadline) {
        try {
            $check = Invoke-RestMethod -Uri "$BaseUrl/health/ready" -TimeoutSec 2
            if ($check.status -eq "ready") {
                $recovered = $true
                break
            }
        }
        catch {
            Start-Sleep -Seconds 2
        }
    }

    if ($recovered) {
        Write-Host "  PASS: product-service recovered and gateway readiness is back to 'ready'" -ForegroundColor Green
        $script:Passed++
    }
    else {
        Write-Host "  FAIL: product-service did not recover within 30s" -ForegroundColor Red
        $script:Failed++
    }
}

Write-Host "`n=== Test Summary ===" -ForegroundColor Yellow
Write-Host "Passed: $script:Passed" -ForegroundColor Green
Write-Host "Failed: $script:Failed" -ForegroundColor $(if ($script:Failed -gt 0) { "Red" } else { "Green" })

if ($script:Failed -gt 0) {
    exit 1
}
exit 0
