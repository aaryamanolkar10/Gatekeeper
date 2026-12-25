$KeepRunning = $false
if ($args -contains '-KeepRunning') { $KeepRunning = $true }
$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
Push-Location $projectRoot
$process = $null

function New-ApiKey {
    $bytes = [byte[]]::new(32)
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    $rng.GetBytes($bytes)
    $rng.Dispose()
    return 'gk_' + [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}

function Get-Status([string]$url, [hashtable]$headers) {
    try { return [int](Invoke-WebRequest -Uri $url -Headers $headers -UseBasicParsing -TimeoutSec 5).StatusCode }
    catch { if ($_.Exception.Response) { return [int]$_.Exception.Response.StatusCode }; throw }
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
    Remove-Item Env:GATEKEEPER_RATE_LIMIT_CAPACITY -ErrorAction SilentlyContinue
    $env:GATEKEEPER_BOOTSTRAP_API_KEY = New-ApiKey
    $process = Start-Process -FilePath $env:ComSpec -ArgumentList @('/c', '.\mvnw.cmd -q spring-boot:run') `
        -WorkingDirectory $projectRoot `
        -RedirectStandardOutput (Join-Path $projectRoot 'target\dashboard-check.out.log') `
        -RedirectStandardError (Join-Path $projectRoot 'target\dashboard-check.err.log') -PassThru
    $ready = $false
    for ($attempt = 0; $attempt -lt 60; $attempt++) {
        try { $null = Invoke-WebRequest 'http://localhost:8081/api/metrics' -UseBasicParsing -TimeoutSec 2; $ready = $true; break }
        catch { if ($process.HasExited) { throw 'Gatekeeper exited before dashboard verification.' }; Start-Sleep -Seconds 2 }
    }
    if (-not $ready) { throw 'Gatekeeper did not become ready for dashboard verification.' }

    $page = Invoke-WebRequest 'http://localhost:8081/dashboard.html' -UseBasicParsing -TimeoutSec 5
    if ($page.StatusCode -ne 200 -or $page.Content -notmatch 'Rate-limit status' -or $page.Content -notmatch 'Check an API key') {
        throw 'Dashboard HTML did not load the expected panels.'
    }
    $initial = Invoke-RestMethod 'http://localhost:8081/api/metrics'
    if ($initial.rateLimitCapacity -ne 10 -or $initial.rateLimitRefillPeriodSeconds -ne 60) {
        throw 'Metrics endpoint returned unexpected rate-limit configuration.'
    }

    $headers = @{ 'X-API-Key' = $env:GATEKEEPER_BOOTSTRAP_API_KEY }
    $successes = 0
    for ($i = 0; $i -lt 10; $i++) {
        if ((Get-Status 'http://localhost:8081/api/test' $headers) -eq 200) { $successes++ }
    }
    $limitedStatus = Get-Status 'http://localhost:8081/api/test' $headers
    $final = Invoke-RestMethod 'http://localhost:8081/api/metrics'
    if ($successes -ne 10 -or $limitedStatus -ne 429 -or $final.rateLimitedRequests -lt 1) {
        throw 'Dashboard and API rate-limit metrics did not agree with the request results.'
    }
    Write-Output "Dashboard HTTP $($page.StatusCode); metrics capacity $($initial.rateLimitCapacity)/$($initial.rateLimitRefillPeriodSeconds)s; API statuses 10x200 then $limitedStatus; metrics rateLimitedRequests=$($final.rateLimitedRequests)."
} finally {
    if (-not $KeepRunning) {
        $listener = Get-NetTCPConnection -LocalPort 8081 -State Listen -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($listener) { Stop-Process -Id $listener.OwningProcess -Force -ErrorAction SilentlyContinue }
        if ($process -and -not $process.HasExited) { Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue }
    }
    Remove-Item Env:GATEKEEPER_BOOTSTRAP_API_KEY -ErrorAction SilentlyContinue
    Pop-Location
}
