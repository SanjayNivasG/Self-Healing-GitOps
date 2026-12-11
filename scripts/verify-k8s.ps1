param(
    [string]$ClusterName = "shopflow-cluster",
    [string]$Namespace = "shopflow",
    [string]$BaseUrl = "http://localhost:30080"
)

$ErrorActionPreference = "Continue"
$ProgressPreference = "SilentlyContinue"

$script:Passed = 0
$script:Failed = 0

function Assert-Command {
    param([string]$Name)
    if (-not (Get-Command $Name -ErrorAction SilentlyContinue)) {
        $machinePath = [Environment]::GetEnvironmentVariable("Path", "Machine")
        $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
        $env:Path = "$machinePath;$userPath"
    }
    if (-not (Get-Command $Name -ErrorAction SilentlyContinue)) {
        Write-Host "ERROR: '$Name' is not installed or not in PATH." -ForegroundColor Red
        exit 1
    }
}

function Invoke-HttpCheck {
    param(
        [string]$Name,
        [string]$Url,
        [int]$ExpectedStatus,
        [scriptblock]$AssertBody
    )

    Write-Host "Checking HTTP: $Name ($Url)" -ForegroundColor Cyan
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

Assert-Command -Name "kubectl"

$contextName = "kind-$ClusterName"
kubectl config use-context $contextName | Out-Null
if ($LASTEXITCODE -ne 0) {
    Write-Host "ERROR: kubectl context '$contextName' not available." -ForegroundColor Red
    exit 1
}

Write-Host "=== Verifying Kubernetes Cluster & Resources ===" -ForegroundColor Yellow

$expectedDeployments = @("api-gateway", "product-service", "order-service")
foreach ($dep in $expectedDeployments) {
    $readyReplicas = kubectl get deployment $dep -n $Namespace -o jsonpath="{.status.readyReplicas}" 2>$null
    if ($LASTEXITCODE -ne 0 -or $readyReplicas -ne "1") {
        Write-Host "  FAIL: Deployment '$dep' readyReplicas='$readyReplicas' (expected '1')" -ForegroundColor Red
        $script:Failed++
    }
    else {
        Write-Host "  PASS: Deployment '$dep' has 1/1 readyReplicas" -ForegroundColor Green
        $script:Passed++
    }

    $svcType = kubectl get service $dep -n $Namespace -o jsonpath="{.spec.type}" 2>$null
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($svcType)) {
        Write-Host "  FAIL: Service '$dep' not found in namespace '$Namespace'" -ForegroundColor Red
        $script:Failed++
    }
    else {
        Write-Host "  PASS: Service '$dep' exists (type: $svcType)" -ForegroundColor Green
        $script:Passed++
    }
}

Write-Host "`n=== Verifying API Gateway Endpoints via Kubernetes ($BaseUrl) ===" -ForegroundColor Yellow

Invoke-HttpCheck -Name "API Gateway Root (/)" -Url "$BaseUrl/" -ExpectedStatus 200 -AssertBody {
    param($json)
    if ($json.application -ne "ShopFlow") { throw "Expected application 'ShopFlow'" }
    if ($json.service -ne "api-gateway") { throw "Expected service 'api-gateway'" }
}

Invoke-HttpCheck -Name "API Gateway Health (/health)" -Url "$BaseUrl/health" -ExpectedStatus 200 -AssertBody {
    param($json)
    if ($json.status -ne "ok") { throw "Expected status 'ok'" }
}

Invoke-HttpCheck -Name "API Gateway Readiness (/health/ready)" -Url "$BaseUrl/health/ready" -ExpectedStatus 200 -AssertBody {
    param($json)
    if ($json.status -ne "ready") { throw "Expected status 'ready'" }
    if ($json.dependencies.'product-service' -ne "ok") { throw "product-service not ok" }
    if ($json.dependencies.'order-service' -ne "ok") { throw "order-service not ok" }
}

Invoke-HttpCheck -Name "Gateway -> Product Service (/products)" -Url "$BaseUrl/products" -ExpectedStatus 200 -AssertBody {
    param($json)
    if ($json.gateway -ne "api-gateway") { throw "Expected gateway 'api-gateway'" }
    if ($json.service -ne "product-service") { throw "Expected service 'product-service'" }
    if (-not $json.products -or $json.products.Count -lt 1) { throw "Expected non-empty products array" }
}

Invoke-HttpCheck -Name "Gateway -> Order Service (/orders)" -Url "$BaseUrl/orders" -ExpectedStatus 200 -AssertBody {
    param($json)
    if ($json.gateway -ne "api-gateway") { throw "Expected gateway 'api-gateway'" }
    if ($json.service -ne "order-service") { throw "Expected service 'order-service'" }
    if (-not $json.orders -or $json.orders.Count -lt 1) { throw "Expected non-empty orders array" }
}

Invoke-HttpCheck -Name "Invalid Route (404)" -Url "$BaseUrl/does-not-exist" -ExpectedStatus 404 -AssertBody {
    param($json)
    if ($json.error -ne "Not Found") { throw "Expected error 'Not Found'" }
}

Write-Host "`n=== Verification Summary ===" -ForegroundColor Yellow
Write-Host "Passed: $script:Passed" -ForegroundColor Green
Write-Host "Failed: $script:Failed" -ForegroundColor $(if ($script:Failed -gt 0) { "Red" } else { "Green" })

if ($script:Failed -gt 0) {
    exit 1
}
exit 0
