$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
$resultsDir = Join-Path $projectRoot 'benchmark-results\v3'
$rawDir = Join-Path $resultsDir 'raw'
$runsDir = Join-Path $resultsDir 'runs'
$logsDir = Join-Path $resultsDir 'k6-logs'
foreach ($directory in @($resultsDir, $rawDir, $runsDir, $logsDir)) {
    New-Item -ItemType Directory -Force -Path $directory | Out-Null
}
Push-Location $projectRoot
$startedPorts = [System.Collections.Generic.List[int]]::new()
$lbStarted = $false
$settings = ConvertFrom-StringData (Get-Content -Raw '.env')
$duration = '10s'
$repetitions = 3
$vusLevels = @(10, 50, 100)
$highCapacity = '1000000'
$allRuns = [System.Collections.Generic.List[object]]::new()
$validationFailures = [System.Collections.Generic.List[string]]::new()
$shareProbe = $null

function New-RandomApiKey {
    $bytes = [byte[]]::new(32)
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    $rng.GetBytes($bytes)
    $rng.Dispose()
    return 'gk_' + [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}

function Start-Gatekeeper([int]$port, [string]$bootstrapKey, [string]$capacity) {
    $env:SERVER_PORT = "$port"
    $env:GATEKEEPER_BOOTSTRAP_API_KEY = $bootstrapKey
    if ($capacity) { $env:GATEKEEPER_RATE_LIMIT_CAPACITY = $capacity }
    else { Remove-Item Env:GATEKEEPER_RATE_LIMIT_CAPACITY -ErrorAction SilentlyContinue }
    $proc = Start-Process -FilePath $env:ComSpec `
        -ArgumentList @('/c', '.\mvnw.cmd -q spring-boot:run') `
        -WorkingDirectory $projectRoot `
        -RedirectStandardOutput (Join-Path $projectRoot "target\benchmark-v2-app-$port.out.log") `
        -RedirectStandardError (Join-Path $projectRoot "target\benchmark-v2-app-$port.err.log") `
        -PassThru
    $startedPorts.Add($port)
    for ($attempt = 0; $attempt -lt 60; $attempt++) {
        try {
            $null = Invoke-WebRequest -Uri "http://localhost:$port/api/metrics" -UseBasicParsing -TimeoutSec 2
            return $proc
        } catch {
            if ($proc.HasExited) { throw "Gatekeeper on port $port exited before becoming ready." }
            Start-Sleep -Seconds 2
        }
    }
    throw "Gatekeeper on port $port did not become ready."
}

function Stop-BenchmarkLoadBalancer {
    if ($script:lbStarted) {
        docker stop gatekeeper-benchmark-lb *> $null
        $script:lbStarted = $false
    }
}

function Stop-GatekeeperPorts {
    foreach ($port in $script:startedPorts) {
        $listeners = Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue
        foreach ($listener in $listeners) {
            Stop-Process -Id $listener.OwningProcess -Force -ErrorAction SilentlyContinue
        }
    }
    $script:startedPorts.Clear()
}

function Start-BenchmarkLoadBalancer([string]$topology) {
    $config = Join-Path $projectRoot "scripts\nginx-$topology.conf"
    docker run --rm -d --name gatekeeper-benchmark-lb `
        -p 127.0.0.1:8083:80 `
        -v "${config}:/etc/nginx/conf.d/default.conf:ro" `
        nginx:1.31.11-alpine *> $null
    if ($LASTEXITCODE -ne 0) { throw 'Could not start the benchmark Nginx load balancer.' }
    $script:lbStarted = $true
    $lastFailure = 'No HTTP response was received.'
    for ($attempt = 0; $attempt -lt 30; $attempt++) {
        try {
            $null = Invoke-WebRequest -Uri 'http://127.0.0.1:8083/api/metrics' -UseBasicParsing -TimeoutSec 2
            return
        } catch {
            $lastFailure = $_.Exception.Message
            Start-Sleep -Milliseconds 500
        }
    }
    $lbLogPath = Join-Path $resultsDir 'nginx-startup-diagnostics.log'
    docker logs gatekeeper-benchmark-lb *> $lbLogPath
    throw "Benchmark Nginx load balancer did not become ready: $lastFailure (diagnostics: $lbLogPath)."
}

function Get-AppMetrics([int]$port) {
    return Invoke-RestMethod -Uri "http://localhost:$port/api/metrics" -TimeoutSec 5
}

function Get-HttpStatus([string]$uri, [hashtable]$headers) {
    try {
        return [int](Invoke-WebRequest -Uri $uri -Headers $headers -UseBasicParsing -TimeoutSec 5).StatusCode
    } catch {
        if ($_.Exception.Response) { return [int]$_.Exception.Response.StatusCode }
        throw
    }
}

function New-ChildApiKey([string]$bootstrapKey) {
    $response = Invoke-RestMethod -Uri 'http://localhost:8081/api/keys' `
        -Method Post -Headers @{ 'X-API-Key' = $bootstrapKey } -TimeoutSec 5
    return $response.apiKey
}

function Get-Median([double[]]$numbers) {
    $ordered = @($numbers | Sort-Object)
    if ($ordered.Count -eq 0) { return 0.0 }
    $middle = [int][math]::Floor($ordered.Count / 2)
    if (($ordered.Count % 2) -eq 1) { return [double]$ordered[$middle] }
    return ([double]$ordered[$middle - 1] + [double]$ordered[$middle]) / 2.0
}

function Invoke-K6Run([string]$scenario, [string]$authCase, [string]$topology,
                      [int]$vus, [int]$repetition, [string]$apiKey) {
    $caseLabel = if ($scenario -eq 'authentication') { "$scenario-$authCase" } else { $scenario }
    $runId = '{0}-{1}-{2}vu-r{3}-{4}' -f $topology, $caseLabel, $vus, $repetition, (Get-Date -Format 'yyyyMMdd-HHmmss')
    $rawRelative = "benchmark-results/v3/raw/$runId.json"
    $runRelative = "benchmark-results/v3/runs/$runId.json"
    $rawContainer = "/work/$rawRelative"
    $runContainer = "/work/$runRelative"
    $logPath = Join-Path $logsDir "$runId.log"
    $previousErrorActionPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        docker run --rm `
            -v "${projectRoot}:/work" -w /work `
            -e "SCENARIO=$scenario" -e "AUTH_CASE=$authCase" -e "TOPOLOGY=$topology" `
            -e "VUS=$vus" -e "DURATION=$duration" -e "REPETITION=$repetition" `
            -e "RUN_ID=$runId" -e 'TARGET_URL=http://host.docker.internal:8083' `
            -e "RAW_SUMMARY_PATH=$rawContainer" -e "RUN_REPORT_PATH=$runContainer" `
            -e "GATEKEEPER_API_KEY=$apiKey" `
            grafana/k6:1.8.3 run /work/scripts/load-test.js *> $logPath
        $k6ExitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }
    $runPath = Join-Path $projectRoot $runRelative
    if (-not (Test-Path $runPath)) { throw "k6 run $runId produced no summary report (exit $k6ExitCode)." }
    $runReport = Get-Content -Raw $runPath | ConvertFrom-Json
    $runReport | Add-Member -NotePropertyName k6ExitCode -NotePropertyValue $k6ExitCode
    $runReport | Add-Member -NotePropertyName k6LogFile -NotePropertyValue "benchmark-results/v3/k6-logs/$runId.log"
    $runReport | ConvertTo-Json -Depth 8 | Set-Content -Encoding utf8 $runPath
    return $runReport
}

try {
    $env:JAVA_HOME = 'C:\Program Files\Java\jdk-24'
    $env:GATEKEEPER_DB_URL = 'jdbc:mysql://localhost:3306/gatekeeper'
    $env:GATEKEEPER_DB_USERNAME = $settings['GATEKEEPER_DB_USERNAME']
    $env:GATEKEEPER_DB_PASSWORD = $settings['GATEKEEPER_DB_PASSWORD']
    $env:GATEKEEPER_REDIS_HOST = 'localhost'
    $env:GATEKEEPER_REDIS_PORT = '6379'
    $env:GATEKEEPER_REDIS_PASSWORD = $settings['GATEKEEPER_REDIS_PASSWORD']

    foreach ($image in @('grafana/k6:1.8.3', 'nginx:1.31.11-alpine')) {
        docker image inspect $image *> $null
        if ($LASTEXITCODE -ne 0) {
            docker pull $image
            if ($LASTEXITCODE -ne 0) { throw "Could not pull benchmark image $image." }
        }
    }

    $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
    $computer = Get-CimInstance Win32_ComputerSystem
    $javaVersion = (Select-String -Path "$env:JAVA_HOME\release" -Pattern '^JAVA_VERSION=').Line -replace '^JAVA_VERSION=', ''
    $machine = [ordered]@{
        capturedAt = (Get-Date).ToString('o')
        operatingSystem = (Get-CimInstance Win32_OperatingSystem).Caption
        processor = $cpu.Name
        logicalProcessors = $cpu.NumberOfLogicalProcessors
        physicalMemoryBytes = [int64]$computer.TotalPhysicalMemory
        javaVersion = $javaVersion
        k6Image = 'grafana/k6:1.8.3'
        loadBalancer = 'nginx:1.31.11-alpine; round-robin upstream; two-instance requests sent to localhost:8083'
        redis = 'Compose redis:7.4-alpine; password required; no RDB/AOF persistence; localhost port 6379'
        mysql = 'Compose mysql:8.4; localhost port 3306; persistent Docker volume'
        defaultRateLimit = '10 requests per minute per API key; continuous refill'
        highRateLimit = "$highCapacity requests per minute per API key; applied only to normal and authentication runs"
        testDurationPerRun = $duration
        repetitionsPerCase = $repetitions
        virtualUsers = $vusLevels
        scenarioDefinitions = @{
            normal = 'Valid keys only; high limit; all responses expected to be HTTP 200.'
            rateLimit = 'Valid key only; configured 10/min limit; HTTP 200 and 429 expected.'
            authentication = 'Separate valid, invalid, and missing-key runs; high limit; 200 expected for valid and 401 expected for invalid/missing.'
        }
        rawApiKeysIncluded = $false
    }

    $scenarioCases = @(
        @{ scenario = 'normal'; authCase = 'valid'; capacity = $highCapacity },
        @{ scenario = 'rate-limit'; authCase = 'valid'; capacity = '' },
        @{ scenario = 'authentication'; authCase = 'valid'; capacity = $highCapacity },
        @{ scenario = 'authentication'; authCase = 'invalid'; capacity = $highCapacity },
        @{ scenario = 'authentication'; authCase = 'missing'; capacity = $highCapacity }
    )

    foreach ($topology in @('single', 'two')) {
        foreach ($case in $scenarioCases) {
            $bootstrapKey = New-RandomApiKey
            Start-Gatekeeper -port 8081 -bootstrapKey $bootstrapKey -capacity $case.capacity | Out-Null
            if ($topology -eq 'two') {
                Start-Gatekeeper -port 8082 -bootstrapKey $bootstrapKey -capacity $case.capacity | Out-Null
            }
            Start-BenchmarkLoadBalancer -topology $topology

            if ($topology -eq 'two' -and $case.scenario -eq 'rate-limit') {
                $probeKey = New-ChildApiKey -bootstrapKey $bootstrapKey
                $probeStatuses = @()
                for ($probeIndex = 0; $probeIndex -lt 10; $probeIndex++) {
                    $probeStatuses += Get-HttpStatus 'http://localhost:8081/api/test' @{ 'X-API-Key' = $probeKey }
                }
                $sharedBucketStatus = Get-HttpStatus 'http://localhost:8082/api/test' @{ 'X-API-Key' = $probeKey }
                $shareProbe = [ordered]@{
                    sameApiKeyUsedAcrossInstances = $true
                    instanceOneFirstTenStatuses = $probeStatuses
                    instanceTwoEleventhStatus = $sharedBucketStatus
                    passed = (($probeStatuses | Where-Object { $_ -eq 200 }).Count -eq 10 -and $sharedBucketStatus -eq 429)
                }
                if (-not $shareProbe.passed) { $validationFailures.Add('Two-instance shared Redis bucket probe did not return 10x200 then 429.') }
            }

            foreach ($vus in $vusLevels) {
                for ($repetition = 1; $repetition -le $repetitions; $repetition++) {
                    $validKey = New-ChildApiKey -bootstrapKey $bootstrapKey
                    $beforeOne = Get-AppMetrics 8081
                    $beforeTwo = if ($topology -eq 'two') { Get-AppMetrics 8082 } else { $null }
                    $run = Invoke-K6Run -scenario $case.scenario -authCase $case.authCase `
                        -topology $topology -vus $vus -repetition $repetition -apiKey $validKey
                    $afterOne = Get-AppMetrics 8081
                    $afterTwo = if ($topology -eq 'two') { Get-AppMetrics 8082 } else { $null }

                    $traffic = [ordered]@{
                        instanceOneRequestDelta = $afterOne.totalRequests - $beforeOne.totalRequests
                        instanceTwoRequestDelta = if ($topology -eq 'two') { $afterTwo.totalRequests - $beforeTwo.totalRequests } else { 0 }
                    }
                    $loadBalanced = $traffic.instanceOneRequestDelta -gt 0 -and `
                        ($topology -eq 'single' -or $traffic.instanceTwoRequestDelta -gt 0)
                    $run | Add-Member -NotePropertyName instanceTraffic -NotePropertyValue $traffic
                    $run | Add-Member -NotePropertyName loadBalancerVerified -NotePropertyValue $loadBalanced
    $runPath = Join-Path $projectRoot "benchmark-results/v3/runs/$($run.runId).json"
                    $run | ConvertTo-Json -Depth 8 | Set-Content -Encoding utf8 $runPath
                    $allRuns.Add($run)

                    if (-not $loadBalanced) { $validationFailures.Add("$($run.runId): expected traffic was not observed on all app instances.") }
                    if ($run.transportTimeoutCount -gt 0) { $validationFailures.Add("$($run.runId): transport timeouts=$($run.transportTimeoutCount).") }
                    if ($run.unexpectedHttpErrorCount -gt 0) { $validationFailures.Add("$($run.runId): unexpected HTTP errors=$($run.unexpectedHttpErrorCount).") }
                    switch ($case.scenario) {
                        'normal' {
                            if ($run.responseCounts.http200 -eq 0 -or $run.responseCounts.http429 -gt 0 -or $run.responseCounts.http401 -gt 0) {
                                $validationFailures.Add("$($run.runId): normal scenario did not remain successful and unthrottled.")
                            }
                        }
                        'rate-limit' {
                            if ($run.responseCounts.http200 -eq 0 -or $run.responseCounts.http429 -eq 0) {
                                $validationFailures.Add("$($run.runId): rate-limit scenario did not observe both 200 and 429.")
                            }
                        }
                        'authentication' {
                            if ($case.authCase -eq 'valid' -and ($run.responseCounts.http200 -eq 0 -or $run.responseCounts.http401 -gt 0 -or $run.responseCounts.http429 -gt 0)) {
                                $validationFailures.Add("$($run.runId): valid authentication scenario returned an unexpected status.")
                            }
                            if ($case.authCase -ne 'valid' -and ($run.responseCounts.http401 -eq 0 -or $run.responseCounts.http200 -gt 0 -or $run.responseCounts.http429 -gt 0)) {
                                $validationFailures.Add("$($run.runId): $($case.authCase) authentication scenario returned an unexpected status.")
                            }
                        }
                    }
                    Write-Output ('{0}/{1}/{2} VUs={3} rep={4}: {5:N1} req/s, p95={6:N2}ms, p99={7:N2}ms, 200={8}, 401={9}, 429={10}, timeouts={11}' -f `
                        $topology, $case.scenario, $case.authCase, $vus, $repetition, $run.requestsPerSecond, `
                        $run.latencyMs.p95, $run.latencyMs.p99, $run.responseCounts.http200, $run.responseCounts.http401, `
                        $run.responseCounts.http429, $run.transportTimeoutCount)
                }
            }
            Stop-BenchmarkLoadBalancer
            Stop-GatekeeperPorts
        }
    }

    $summaries = [System.Collections.Generic.List[object]]::new()
    $groups = $allRuns | Group-Object { "{0}|{1}|{2}|{3}" -f $_.scenario, $_.authCase, $_.topology, $_.virtualUsers }
    foreach ($group in $groups) {
        $items = @($group.Group)
        $first = $items[0]
        $summaries.Add([ordered]@{
            scenario = $first.scenario
            authCase = $first.authCase
            topology = $first.topology
            virtualUsers = $first.virtualUsers
            repetitions = $items.Count
            median = [ordered]@{
                requestsPerSecond = Get-Median @($items | ForEach-Object { [double]$_.requestsPerSecond })
                averageLatencyMs = Get-Median @($items | ForEach-Object { [double]$_.latencyMs.average })
                p95LatencyMs = Get-Median @($items | ForEach-Object { [double]$_.latencyMs.p95 })
                p99LatencyMs = Get-Median @($items | ForEach-Object { [double]$_.latencyMs.p99 })
                rejectionAverageLatencyMs = Get-Median @($items | ForEach-Object { [double]$_.rateLimitRejectionLatencyMs.average })
                rejectionP95LatencyMs = Get-Median @($items | ForEach-Object { [double]$_.rateLimitRejectionLatencyMs.p95 })
                rejectionP99LatencyMs = Get-Median @($items | ForEach-Object { [double]$_.rateLimitRejectionLatencyMs.p99 })
                http200 = Get-Median @($items | ForEach-Object { [double]$_.responseCounts.http200 })
                http401 = Get-Median @($items | ForEach-Object { [double]$_.responseCounts.http401 })
                http429 = Get-Median @($items | ForEach-Object { [double]$_.responseCounts.http429 })
                http503 = Get-Median @($items | ForEach-Object { [double]$_.responseCounts.http503 })
                otherHttp = Get-Median @($items | ForEach-Object { [double]$_.responseCounts.otherHttp })
                transportTimeouts = Get-Median @($items | ForEach-Object { [double]$_.transportTimeoutCount })
                unexpectedHttpErrors = Get-Median @($items | ForEach-Object { [double]$_.unexpectedHttpErrorCount })
                unexpectedHttpErrorRatePercent = Get-Median @($items | ForEach-Object { [double]$_.unexpectedHttpErrorRatePercent })
                instanceOneRequestDelta = Get-Median @($items | ForEach-Object { [double]$_.instanceTraffic.instanceOneRequestDelta })
                instanceTwoRequestDelta = Get-Median @($items | ForEach-Object { [double]$_.instanceTraffic.instanceTwoRequestDelta })
            }
            statusValidationPassed = @($items | Where-Object { $_.unexpectedHttpErrorCount -gt 0 -or $_.transportTimeoutCount -gt 0 }).Count -eq 0
            allRuns = @($items | ForEach-Object { $_.runId })
        })
    }

    $benchmark = [ordered]@{
        machineAndConfiguration = $machine
        loadBalancer = [ordered]@{
            image = 'nginx:1.31.11-alpine'
            algorithm = 'round-robin'
            singleInstanceTarget = 'Gatekeeper localhost:8081 through localhost:8083 Nginx'
            twoInstanceTargets = @('Gatekeeper localhost:8081', 'Gatekeeper localhost:8082')
            observedTrafficOnBothInstances = @($allRuns | Where-Object { $_.topology -eq 'two' -and -not $_.loadBalancerVerified }).Count -eq 0
            sharedRedisBucketProbe = $shareProbe
        }
        repetitionCount = $repetitions
        rawApiKeysIncluded = $false
        validationsPassed = $validationFailures.Count -eq 0
        validationFailures = @($validationFailures)
        medians = @($summaries)
        rawRuns = @($allRuns | ForEach-Object { $_.runId })
    }
    $benchmark | ConvertTo-Json -Depth 12 | Set-Content -Encoding utf8 (Join-Path $resultsDir 'benchmark-report.json')

    $markdown = [System.Collections.Generic.List[string]]::new()
    $markdown.Add('# Gatekeeper k6 benchmark v2')
    $markdown.Add('')
    $markdown.Add("Captured: $($machine.capturedAt)")
    $markdown.Add("Machine: $($machine.operatingSystem); $($machine.processor); $($machine.logicalProcessors) logical processors; $([math]::Round($machine.physicalMemoryBytes / 1GB, 1)) GiB RAM; Java $($machine.javaVersion)")
    $markdown.Add('Services: MySQL mysql:8.4 with persistent volume; Redis redis:7.4-alpine, authenticated, no RDB/AOF; load balancer nginx:1.31.11-alpine round-robin.')
    $markdown.Add("Each k6 run lasted $duration, repeated $repetitions times at each listed VU level. All cases used the same machine and ran sequentially.")
    $markdown.Add('Normal and authentication scenarios used a 1,000,000/min per-key limit. Rate-limit scenarios used the configured 10/min limit.')
    $markdown.Add('HTTP 401 and 429 are expected only for their designated authentication and rate-limit cases. Unexpected HTTP statuses exclude transport timeouts, which are reported separately.')
    $markdown.Add('')
    $markdown.Add('## Scenario A: normal API performance')
    $markdown.Add('')
    $markdown.Add('| Topology | VUs | Median req/s | Avg ms | p95 ms | p99 ms | HTTP 200 | 401 | 429 | Timeouts |')
    $markdown.Add('|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|')
    foreach ($summary in $summaries | Where-Object { $_.scenario -eq 'normal' } | Sort-Object topology, virtualUsers) {
        $m = $summary.median
        $markdown.Add(('| {0} | {1} | {2:N2} | {3:N2} | {4:N2} | {5:N2} | {6:N0} | {7:N0} | {8:N0} | {9:N0} |' -f `
            $summary.topology, $summary.virtualUsers, $m.requestsPerSecond, $m.averageLatencyMs, $m.p95LatencyMs, $m.p99LatencyMs, $m.http200, $m.http401, $m.http429, $m.transportTimeouts))
    }
    $markdown.Add('')
    $markdown.Add('## Scenario B: rate-limiting performance')
    $markdown.Add('')
    $markdown.Add('| Topology | VUs | Median req/s | Avg ms | p95 ms | p99 ms | 200 | 429 | Rejection avg ms | Rejection p95 ms | Rejection p99 ms | Timeouts |')
    $markdown.Add('|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|')
    foreach ($summary in $summaries | Where-Object { $_.scenario -eq 'rate-limit' } | Sort-Object topology, virtualUsers) {
        $m = $summary.median
        $markdown.Add(('| {0} | {1} | {2:N2} | {3:N2} | {4:N2} | {5:N2} | {6:N0} | {7:N0} | {8:N2} | {9:N2} | {10:N2} | {11:N0} |' -f `
            $summary.topology, $summary.virtualUsers, $m.requestsPerSecond, $m.averageLatencyMs, $m.p95LatencyMs, $m.p99LatencyMs, $m.http200, $m.http429, $m.rejectionAverageLatencyMs, $m.rejectionP95LatencyMs, $m.rejectionP99LatencyMs, $m.transportTimeouts))
    }
    $markdown.Add('')
    $markdown.Add('## Scenario C: authentication performance')
    $markdown.Add('')
    $markdown.Add('| Auth case | Topology | VUs | Median req/s | Avg ms | p95 ms | p99 ms | HTTP 200 | HTTP 401 | Unexpected HTTP | Timeouts |')
    $markdown.Add('|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|')
    foreach ($summary in $summaries | Where-Object { $_.scenario -eq 'authentication' } | Sort-Object authCase, topology, virtualUsers) {
        $m = $summary.median
        $markdown.Add(('| {0} | {1} | {2} | {3:N2} | {4:N2} | {5:N2} | {6:N2} | {7:N0} | {8:N0} | {9:N0} | {10:N0} |' -f `
            $summary.authCase, $summary.topology, $summary.virtualUsers, $m.requestsPerSecond, $m.averageLatencyMs, $m.p95LatencyMs, $m.p99LatencyMs, $m.http200, $m.http401, $m.unexpectedHttpErrors, $m.transportTimeouts))
    }
    $markdown.Add('')
    $markdown.Add("Two-instance traffic verification: $($benchmark.loadBalancer.observedTrafficOnBothInstances). Each run recorded local request deltas for both instances. Shared bucket probe: $($null -ne $shareProbe -and $shareProbe.passed) (10 HTTP 200 through instance one, then HTTP 429 through instance two).")
    $markdown.Add("Validation: $($benchmark.validationsPassed).")
    if ($validationFailures.Count -gt 0) {
        $markdown.Add('')
        $markdown.Add('Validation observations:')
        foreach ($failure in $validationFailures) { $markdown.Add("- $failure") }
    }
    $markdown.Add('')
    $markdown.Add('Raw k6 aggregate JSON summaries are saved in `raw/`; normalized per-run JSON files are in `runs/`. Each median uses three measured repetitions. No raw API keys are included in the reports.')
    $markdown -join "`r`n" | Set-Content -Encoding utf8 (Join-Path $resultsDir 'benchmark-report.md')

    Write-Output "Saved $($allRuns.Count) raw k6 JSON summaries and normalized run reports."
    Write-Output "Structured report: $resultsDir\benchmark-report.json"
    Write-Output "Markdown report: $resultsDir\benchmark-report.md"
    Write-Output "Validations passed: $($benchmark.validationsPassed)"
    if ($validationFailures.Count -gt 0) { exit 1 }
} finally {
    Stop-BenchmarkLoadBalancer
    Stop-GatekeeperPorts
    Remove-Item Env:GATEKEEPER_BOOTSTRAP_API_KEY -ErrorAction SilentlyContinue
    Remove-Item Env:GATEKEEPER_RATE_LIMIT_CAPACITY -ErrorAction SilentlyContinue
    Pop-Location
}
