$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
$resultsRelative = 'benchmark-results/final-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
$resultsDir = Join-Path $projectRoot ($resultsRelative.Replace('/', '\'))
$rawDir = Join-Path $resultsDir 'raw'
$runsDir = Join-Path $resultsDir 'runs'
$settings = ConvertFrom-StringData (Get-Content -Raw (Join-Path $projectRoot '.env'))
$duration = '20s'
$capacity = '1000000'
$startedPorts = [System.Collections.Generic.List[int]]::new()
$lbStarted = $false
$runs = [System.Collections.Generic.List[object]]::new()
New-Item -ItemType Directory -Force -Path $rawDir, $runsDir | Out-Null
Push-Location $projectRoot

function New-ApiKey {
    $bytes = [byte[]]::new(32)
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    $rng.GetBytes($bytes)
    $rng.Dispose()
    return 'gk_' + [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}

function Start-App([int]$port, [string]$apiKey) {
    $env:SERVER_PORT = "$port"
    $env:GATEKEEPER_BOOTSTRAP_API_KEY = $apiKey
    $env:GATEKEEPER_RATE_LIMIT_CAPACITY = $capacity
    $process = Start-Process -FilePath $env:ComSpec -ArgumentList @('/c', '.\mvnw.cmd -q spring-boot:run') `
        -WorkingDirectory $projectRoot `
        -RedirectStandardOutput (Join-Path $projectRoot "target\final-benchmark-app-$port.out.log") `
        -RedirectStandardError (Join-Path $projectRoot "target\final-benchmark-app-$port.err.log") -PassThru
    $startedPorts.Add($port)
    for ($attempt = 0; $attempt -lt 60; $attempt++) {
        try { $null = Invoke-WebRequest "http://localhost:$port/api/metrics" -UseBasicParsing -TimeoutSec 2; return }
        catch { if ($process.HasExited) { throw "Gatekeeper on port $port exited during startup." }; Start-Sleep -Seconds 2 }
    }
    throw "Gatekeeper on port $port did not become ready."
}

function Stop-App {
    foreach ($port in $startedPorts) {
        Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue | ForEach-Object {
            Stop-Process -Id $_.OwningProcess -Force -ErrorAction SilentlyContinue
        }
    }
    $startedPorts.Clear()
}

function Stop-LoadBalancer {
    if ($script:lbStarted) { docker stop gatekeeper-final-benchmark-lb *> $null; $script:lbStarted = $false }
}

function Start-LoadBalancer([string]$topology) {
    $config = Join-Path $projectRoot "scripts\nginx-$topology.conf"
    docker run --rm -d --name gatekeeper-final-benchmark-lb -p 127.0.0.1:8083:80 `
        -v "${config}:/etc/nginx/conf.d/default.conf:ro" nginx:1.31.11-alpine *> $null
    if ($LASTEXITCODE -ne 0) { throw 'Could not start Nginx for final benchmark.' }
    $script:lbStarted = $true
    for ($attempt = 0; $attempt -lt 30; $attempt++) {
        try { $null = Invoke-WebRequest 'http://127.0.0.1:8083/api/metrics' -UseBasicParsing -TimeoutSec 2; return }
        catch { Start-Sleep -Milliseconds 500 }
    }
    throw 'Nginx did not route to Gatekeeper during final benchmark startup.'
}

try {
    $env:JAVA_HOME = 'C:\Program Files\Java\jdk-24'
    $env:GATEKEEPER_DB_URL = 'jdbc:mysql://localhost:3306/gatekeeper'
    $env:GATEKEEPER_DB_USERNAME = $settings['GATEKEEPER_DB_USERNAME']
    $env:GATEKEEPER_DB_PASSWORD = $settings['GATEKEEPER_DB_PASSWORD']
    $env:GATEKEEPER_REDIS_HOST = 'localhost'
    $env:GATEKEEPER_REDIS_PORT = '6379'
    $env:GATEKEEPER_REDIS_PASSWORD = $settings['GATEKEEPER_REDIS_PASSWORD']
    $machine = [ordered]@{
        capturedAt = (Get-Date).ToString('o')
        operatingSystem = (Get-CimInstance Win32_OperatingSystem).Caption
        processor = (Get-CimInstance Win32_Processor | Select-Object -First 1).Name
        logicalProcessors = (Get-CimInstance Win32_Processor | Select-Object -First 1).NumberOfLogicalProcessors
        physicalMemoryBytes = [int64](Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory
        javaVersion = (Select-String -Path "$env:JAVA_HOME\release" -Pattern '^JAVA_VERSION=').Line -replace '^JAVA_VERSION=', ''
        duration = $duration
        rateLimitOverride = "$capacity per minute per key"
        k6 = 'grafana/k6:1.8.3'
        nginx = 'nginx:1.31.11-alpine; round-robin'
        mysql = 'mysql:8.4; existing Compose service'
        redis = 'redis:7.4-alpine; existing Compose service; no persistence'
    }

    foreach ($topology in @('single', 'two')) {
        $key = New-ApiKey
        Start-App 8081 $key
        if ($topology -eq 'two') { Start-App 8082 $key }
        Start-LoadBalancer $topology

        foreach ($vus in @(10, 50, 100)) {
            $beforeOne = Invoke-RestMethod 'http://localhost:8081/api/metrics'
            $beforeTwo = if ($topology -eq 'two') { Invoke-RestMethod 'http://localhost:8082/api/metrics' } else { $null }
            $runId = "${topology}-normal-${vus}vu"
            $rawPath = Join-Path $rawDir "$runId.json"
            $summaryPath = Join-Path $runsDir "$runId.json"
            $logPath = Join-Path $resultsDir "$runId.log"
            $previousPreference = $ErrorActionPreference
            try {
                $ErrorActionPreference = 'Continue'
                docker run --rm -v "${projectRoot}:/work" -w /work `
                    -e 'SCENARIO=normal' -e 'AUTH_CASE=valid' -e "TOPOLOGY=$topology" `
                    -e "VUS=$vus" -e "DURATION=$duration" -e 'REPETITION=1' `
                    -e "RUN_ID=$runId" -e 'TARGET_URL=http://host.docker.internal:8083' `
                    -e "RAW_SUMMARY_PATH=/work/$resultsRelative/raw/$runId.json" `
                    -e "RUN_REPORT_PATH=/work/$resultsRelative/runs/$runId.json" `
                    -e "GATEKEEPER_API_KEY=$key" grafana/k6:1.8.3 run /work/scripts/load-test.js *> $logPath
                $exitCode = $LASTEXITCODE
            } finally { $ErrorActionPreference = $previousPreference }
            if ($exitCode -ne 0) { throw "k6 failed for $runId with exit code $exitCode." }
            if (-not (Test-Path $rawPath) -or -not (Test-Path $summaryPath)) { throw "k6 did not create raw JSON for $runId." }
            $run = Get-Content -Raw $summaryPath | ConvertFrom-Json
            $afterOne = Invoke-RestMethod 'http://localhost:8081/api/metrics'
            $afterTwo = if ($topology -eq 'two') { Invoke-RestMethod 'http://localhost:8082/api/metrics' } else { $null }
            $run | Add-Member -NotePropertyName k6ExitCode -NotePropertyValue $exitCode
            $run | Add-Member -NotePropertyName instanceOneRequests -NotePropertyValue ($afterOne.totalRequests - $beforeOne.totalRequests)
            $run | Add-Member -NotePropertyName instanceTwoRequests -NotePropertyValue $(if ($topology -eq 'two') { $afterTwo.totalRequests - $beforeTwo.totalRequests } else { 0 })
            $run | ConvertTo-Json -Depth 8 | Set-Content -Encoding utf8 $summaryPath
            $runs.Add($run)
            Write-Output ('{0} {1} VUs: {2:N1} req/s, avg {3:N1} ms, p95 {4:N1} ms, p99 {5:N1} ms, 200={6}, timeouts={7}' -f `
                $topology, $vus, $run.requestsPerSecond, $run.latencyMs.average, $run.latencyMs.p95, $run.latencyMs.p99, `
                $run.responseCounts.http200, $run.transportTimeoutCount)
        }
        Stop-LoadBalancer
        Stop-App
    }

    $allTimeouts = ($runs | Measure-Object -Property transportTimeoutCount -Sum).Sum
    $allUnexpected = ($runs | Measure-Object -Property unexpectedHttpErrorCount -Sum).Sum
    $trafficPassed = @($runs | Where-Object { $_.instanceOneRequests -le 0 -or ($_.topology -eq 'two' -and $_.instanceTwoRequests -le 0) }).Count -eq 0
    $report = [ordered]@{
        machineAndConfiguration = $machine
        scenario = 'Normal API performance; valid keys; high limit; one final run per VU/topology point'
        rawApiKeysIncluded = $false
        requestTimeout = '10s (unchanged; prior evidence showed k6 transport timeouts at this setting and no server-side 5xx failures)'
        unexpectedHttpErrors = $allUnexpected
        transportTimeouts = $allTimeouts
        bothInstancesReceivedTraffic = $trafficPassed
        runs = @($runs)
    }
    $report | ConvertTo-Json -Depth 10 | Set-Content -Encoding utf8 (Join-Path $resultsDir 'benchmark-report.json')
    $markdown = @(
        '# Gatekeeper final controlled benchmark'
        ''
        "Captured: $($machine.capturedAt)"
        "Machine: $($machine.operatingSystem); $($machine.processor); $($machine.logicalProcessors) logical processors; $([math]::Round($machine.physicalMemoryBytes / 1GB, 1)) GiB RAM; Java $($machine.javaVersion)"
        "Scenario: valid API keys, configured limit raised to $capacity/min, $duration per point; single and two app instances behind Nginx."
        'The same machine and MySQL/Redis services were used sequentially. One measured run per VU/topology point; these are not medians.'
        "Unexpected HTTP responses: $allUnexpected. Transport timeouts: $allTimeouts. Request timeout remains 10s and all timeouts are reported."
        ''
        '| Topology | VUs | Requests/sec | Avg ms | p95 ms | p99 ms | HTTP 200 | HTTP 429 | Timeouts | App 1 requests | App 2 requests |'
        '|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|'
    )
    foreach ($run in $runs) {
        $markdown += ('| {0} | {1} | {2:N2} | {3:N2} | {4:N2} | {5:N2} | {6} | {7} | {8} | {9} | {10} |' -f `
            $run.topology, $run.virtualUsers, $run.requestsPerSecond, $run.latencyMs.average, $run.latencyMs.p95, `
            $run.latencyMs.p99, $run.responseCounts.http200, $run.responseCounts.http429, $run.transportTimeoutCount, `
            $run.instanceOneRequests, $run.instanceTwoRequests)
    }
    $markdown += @('', 'Interpretation: compare these local results as one controlled snapshot only. k6, Nginx, Gatekeeper, MySQL and Redis share this host, so this test does not isolate which component contributes to latency or timeouts.')
    $markdown -join "`r`n" | Set-Content -Encoding utf8 (Join-Path $resultsDir 'benchmark-report.md')
    Write-Output "Final benchmark reports: $resultsDir"
} finally {
    Stop-LoadBalancer
    Stop-App
    Remove-Item Env:GATEKEEPER_BOOTSTRAP_API_KEY -ErrorAction SilentlyContinue
    Remove-Item Env:GATEKEEPER_RATE_LIMIT_CAPACITY -ErrorAction SilentlyContinue
    Pop-Location
}
