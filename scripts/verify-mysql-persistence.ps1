$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
Push-Location $projectRoot
$appProcess = $null

function Start-Gatekeeper([string]$label) {
    $stdoutPath = Join-Path $projectRoot "target\mysql-app-$label.out.log"
    $stderrPath = Join-Path $projectRoot "target\mysql-app-$label.err.log"
    $process = Start-Process -FilePath $env:ComSpec `
        -ArgumentList @('/c', '.\mvnw.cmd -q spring-boot:run') `
        -WorkingDirectory $projectRoot `
        -RedirectStandardOutput $stdoutPath `
        -RedirectStandardError $stderrPath `
        -PassThru

    for ($attempt = 0; $attempt -lt 45; $attempt++) {
        try {
            $null = Invoke-WebRequest -Uri 'http://localhost:8081/api/metrics' -UseBasicParsing
            return $process
        } catch {
            if ($process.HasExited) {
                throw "Gatekeeper process exited before becoming ready (exit $($process.ExitCode))."
            }
            Start-Sleep -Seconds 2
        }
    }
    throw 'Gatekeeper did not become ready on port 8081.'
}

function Stop-Gatekeeper {
    $listener = Get-NetTCPConnection -LocalPort 8081 -State Listen -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($listener) {
        Stop-Process -Id $listener.OwningProcess -Force -ErrorAction SilentlyContinue
    }
    if ($script:appProcess -and -not $script:appProcess.HasExited) {
        Stop-Process -Id $script:appProcess.Id -Force -ErrorAction SilentlyContinue
    }
    Start-Sleep -Seconds 2
}

try {
    $settings = ConvertFrom-StringData (Get-Content -Raw '.env')
    $env:JAVA_HOME = 'C:\Program Files\Java\jdk-24'
    $env:GATEKEEPER_DB_URL = 'jdbc:mysql://localhost:3306/gatekeeper'
    $env:GATEKEEPER_DB_USERNAME = $settings['GATEKEEPER_DB_USERNAME']
    $env:GATEKEEPER_DB_PASSWORD = $settings['GATEKEEPER_DB_PASSWORD']
    $env:GATEKEEPER_REDIS_HOST = 'localhost'
    $env:GATEKEEPER_REDIS_PORT = '6379'
    $env:GATEKEEPER_REDIS_PASSWORD = $settings['GATEKEEPER_REDIS_PASSWORD']
    $env:SERVER_PORT = '8081'

    $keyBytes = New-Object byte[] 32
    $rng = New-Object System.Security.Cryptography.RNGCryptoServiceProvider
    $rng.GetBytes($keyBytes)
    $env:GATEKEEPER_BOOTSTRAP_API_KEY = 'gk_' + [Convert]::ToBase64String($keyBytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')

    $appProcess = Start-Gatekeeper 'first'
    $bootstrapStatus = [int](Invoke-WebRequest -Uri 'http://localhost:8081/api/test' `
        -Headers @{ 'X-API-Key' = $env:GATEKEEPER_BOOTSTRAP_API_KEY } -UseBasicParsing).StatusCode
    $createdResponse = Invoke-WebRequest -Uri 'http://localhost:8081/api/keys' -Method Post `
        -Headers @{ 'X-API-Key' = $env:GATEKEEPER_BOOTSTRAP_API_KEY } -UseBasicParsing
    $createdStatus = [int]$createdResponse.StatusCode
    $createdKey = ($createdResponse.Content | ConvertFrom-Json).apiKey
    $createdKeyStatus = [int](Invoke-WebRequest -Uri 'http://localhost:8081/api/test' `
        -Headers @{ 'X-API-Key' = $createdKey } -UseBasicParsing).StatusCode

    try {
        $invalidStatus = [int](Invoke-WebRequest -Uri 'http://localhost:8081/api/test' `
            -Headers @{ 'X-API-Key' = 'invalid-api-key' } -UseBasicParsing).StatusCode
    } catch {
        $invalidStatus = [int]$_.Exception.Response.StatusCode
    }

    Stop-Gatekeeper
    $appProcess = Start-Gatekeeper 'second'
    $afterRestartStatus = [int](Invoke-WebRequest -Uri 'http://localhost:8081/api/test' `
        -Headers @{ 'X-API-Key' = $createdKey } -UseBasicParsing).StatusCode
    try {
        $invalidAfterRestartStatus = [int](Invoke-WebRequest -Uri 'http://localhost:8081/api/test' `
            -Headers @{ 'X-API-Key' = 'invalid-api-key' } -UseBasicParsing).StatusCode
    } catch {
        $invalidAfterRestartStatus = [int]$_.Exception.Response.StatusCode
    }

    if ($bootstrapStatus -ne 200 -or $createdStatus -ne 201 -or $createdKeyStatus -ne 200 `
            -or $invalidStatus -ne 401 -or $afterRestartStatus -ne 200 -or $invalidAfterRestartStatus -ne 401) {
        throw 'MySQL API key persistence verification failed; inspect the emitted status summary.'
    }

    Write-Output "Bootstrap key validation: $bootstrapStatus"
    Write-Output "Key creation: $createdStatus; created key validation: $createdKeyStatus"
    Write-Output "Invalid key before restart: $invalidStatus"
    Write-Output "Created key after application restart: $afterRestartStatus"
    Write-Output "Invalid key after restart: $invalidAfterRestartStatus"
} finally {
    Stop-Gatekeeper
    Pop-Location
}
