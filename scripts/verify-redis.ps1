$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
Push-Location $projectRoot
$appProcess = $null

function Get-StatusCode([string]$uri, [hashtable]$headers) {
    try {
        return [int](Invoke-WebRequest -Uri $uri -Headers $headers -UseBasicParsing).StatusCode
    } catch {
        if ($_.Exception.Response) {
            return [int]$_.Exception.Response.StatusCode
        }
        throw
    }
}

function Start-Gatekeeper {
    $appProcess = Start-Process -FilePath $env:ComSpec `
        -ArgumentList @('/c', '.\mvnw.cmd -q spring-boot:run') `
        -WorkingDirectory $projectRoot `
        -RedirectStandardOutput (Join-Path $projectRoot 'target\redis-check.out.log') `
        -RedirectStandardError (Join-Path $projectRoot 'target\redis-check.err.log') `
        -PassThru
    for ($attempt = 0; $attempt -lt 45; $attempt++) {
        try {
            $null = Invoke-WebRequest -Uri 'http://localhost:8081/api/metrics' -UseBasicParsing
            return $appProcess
        } catch {
            if ($appProcess.HasExited) { throw 'Gatekeeper exited before becoming ready.' }
            Start-Sleep -Seconds 2
        }
    }
    throw 'Gatekeeper did not become ready on port 8081.'
}

function Stop-Gatekeeper {
    $listener = Get-NetTCPConnection -LocalPort 8081 -State Listen -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($listener) { Stop-Process -Id $listener.OwningProcess -Force -ErrorAction SilentlyContinue }
    if ($script:appProcess -and -not $script:appProcess.HasExited) {
        Stop-Process -Id $script:appProcess.Id -Force -ErrorAction SilentlyContinue
    }
    Start-Sleep -Seconds 2
}

try {
    $settings = ConvertFrom-StringData (Get-Content -Raw '.env')
    $env:JAVA_HOME = 'C:\Program Files\Java\jdk-24'
    $env:SERVER_PORT = '8081'
    $env:GATEKEEPER_DB_URL = 'jdbc:mysql://localhost:3306/gatekeeper'
    $env:GATEKEEPER_DB_USERNAME = $settings['GATEKEEPER_DB_USERNAME']
    $env:GATEKEEPER_DB_PASSWORD = $settings['GATEKEEPER_DB_PASSWORD']
    $env:GATEKEEPER_REDIS_HOST = 'localhost'
    $env:GATEKEEPER_REDIS_PORT = '6379'
    $env:GATEKEEPER_REDIS_PASSWORD = $settings['GATEKEEPER_REDIS_PASSWORD']

    $keyBytes = New-Object byte[] 32
    $rng = New-Object System.Security.Cryptography.RNGCryptoServiceProvider
    $rng.GetBytes($keyBytes)
    $env:GATEKEEPER_BOOTSTRAP_API_KEY = 'gk_' + [Convert]::ToBase64String($keyBytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
    $headers = @{ 'X-API-Key' = $env:GATEKEEPER_BOOTSTRAP_API_KEY }

    $appProcess = Start-Gatekeeper
    $normalStatuses = @()
    for ($i = 0; $i -lt 10; $i++) {
        $normalStatuses += Get-StatusCode 'http://localhost:8081/api/test' $headers
    }
    $eleventhStatus = Get-StatusCode 'http://localhost:8081/api/test' $headers

    docker compose restart redis | Out-Null
    $afterRestartStatus = 0
    for ($attempt = 0; $attempt -lt 30 -and $afterRestartStatus -ne 200; $attempt++) {
        Start-Sleep -Milliseconds 500
        $afterRestartStatus = Get-StatusCode 'http://localhost:8081/api/test' $headers
    }

    docker compose stop redis | Out-Null
    $outageStatus = Get-StatusCode 'http://localhost:8081/api/test' $headers
    docker compose start redis | Out-Null
    $recoveredStatus = 0
    for ($attempt = 0; $attempt -lt 30 -and $recoveredStatus -ne 200; $attempt++) {
        Start-Sleep -Milliseconds 500
        $recoveredStatus = Get-StatusCode 'http://localhost:8081/api/test' $headers
    }

    if (($normalStatuses | Where-Object { $_ -eq 200 }).Count -ne 10 -or $eleventhStatus -ne 429 `
            -or $afterRestartStatus -ne 200 -or $outageStatus -ne 503 -or $recoveredStatus -ne 200) {
        throw 'Redis rate-limit integration verification failed.'
    }

    Write-Output "Initial requests: 10 returned 200; 11th returned $eleventhStatus"
    Write-Output "Request after Redis restart: $afterRestartStatus"
    Write-Output "Request during Redis outage: $outageStatus"
    Write-Output "Request after Redis recovery: $recoveredStatus"
} finally {
    docker compose start redis | Out-Null
    Stop-Gatekeeper
    Pop-Location
}
