# Gatekeeper

Gatekeeper is a Java 24 / Spring Boot 3.5 API key gateway. API key records persist in MySQL, rate-limit buckets are shared through Redis, H2 is used by automated tests, and a lightweight operations dashboard is served by Spring Boot.

## Architecture

```text
API client ──> Spring Boot filter ──> API key service / MySQL
                     │
                     └── atomic token-bucket Lua script ──> Redis

Browser ──> /dashboard.html ──> /api/metrics (per-process counters)
```

The request filter validates API keys against their stored SHA-256 hashes, then asks Redis to refill and consume a token atomically. Redis keys use SHA-256 fingerprints, not raw API keys. MySQL stores persistent API key records. Redis stores temporary bucket state and is configured without RDB/AOF persistence. Metrics are process-local; when running two app instances, each instance reports its own counters.

## Technology stack

- Java 24 and Spring Boot 3.5
- Maven Wrapper for reproducible builds
- Spring Web, Spring Data JPA, and Spring Data Redis
- MySQL for persistent API key hashes; H2 for automated tests
- Redis 7.4 with an atomic Lua token-bucket script
- JUnit 5 and Mockito
- Grafana k6 and Nginx for repeatable load tests
- Static HTML dashboard served by Spring Boot

## Project layout

```text
src/main/java/com/gatekeeper/   Application, API, persistence, auth, metrics, rate limiting
src/main/resources/             Runtime configuration, Lua script, dashboard
src/test/                       H2 and Redis-backed automated tests
scripts/                        Verification and benchmark runners; Nginx configs
benchmark-results/              Preserved raw runs and benchmark reports
compose.yaml                    Local MySQL and Redis services
.mvn/wrapper/                   Maven Wrapper configuration
```

## Requirements

- Java 24
- Docker Desktop with its engine running for local MySQL and Redis containers
- Internet access on the first Maven Wrapper run and first database image pulls

Docker Desktop is not installed by the project setup. Start the existing Docker Desktop application before using Compose.

## Start MySQL and Gatekeeper

In PowerShell, create a local Compose environment file and replace the sample passwords with long local secrets:

```powershell
Copy-Item .env.example .env
notepad .env
docker compose up -d
```

Set the database connection in the PowerShell session where Gatekeeper will run. Enter the same database password you set in `.env` when prompted:

```powershell
$env:JAVA_HOME = 'C:\Program Files\Java\jdk-24'
$env:GATEKEEPER_DB_URL = 'jdbc:mysql://localhost:3306/gatekeeper'
$env:GATEKEEPER_DB_USERNAME = 'gatekeeper'
$securePassword = Read-Host 'Gatekeeper database password' -AsSecureString
$env:GATEKEEPER_DB_PASSWORD = [Net.NetworkCredential]::new('', $securePassword).Password
$env:GATEKEEPER_REDIS_HOST = 'localhost'
$env:GATEKEEPER_REDIS_PORT = '6379'
$secureRedisPassword = Read-Host 'Gatekeeper Redis password' -AsSecureString
$env:GATEKEEPER_REDIS_PASSWORD = [Net.NetworkCredential]::new('', $secureRedisPassword).Password
```

On the first start, set a high-entropy bootstrap API key in the same session. This Windows PowerShell-compatible example generates 32 random bytes and keeps the key in the environment without printing it:

```powershell
$keyBytes = [byte[]]::new(32)
$rng = [Security.Cryptography.RandomNumberGenerator]::Create()
$rng.GetBytes($keyBytes)
$rng.Dispose()
$env:GATEKEEPER_BOOTSTRAP_API_KEY = 'gk_' + [Convert]::ToBase64String($keyBytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
```

Run the application:

```powershell
.\mvnw.cmd spring-boot:run
```

Keep the bootstrap key available to your client. Gatekeeper stores only its SHA-256 hash and never logs the raw value. The bootstrap key setting is idempotent: starting again with the same value does not create duplicate records. Additional keys are returned once by the authenticated `POST /api/keys` endpoint.

The MySQL container stores its data in the `gatekeeper-mysql-data` Docker volume. Stopping or restarting the container preserves API key records. Existing keys from the former local H2 runtime database are not migrated automatically. Redis is bound to localhost and runs without disk persistence because rate-limit buckets are temporary; restarting Redis clears bucket state.

## API

```powershell
Invoke-RestMethod http://localhost:8080/api/test -Headers @{ 'X-API-Key' = $env:GATEKEEPER_BOOTSTRAP_API_KEY }

# Issue a key; keep it in a variable so it is not echoed to the console.
$issued = Invoke-RestMethod http://localhost:8080/api/keys -Method Post `
  -Headers @{ 'X-API-Key' = $env:GATEKEEPER_BOOTSTRAP_API_KEY }
$apiKey = $issued.apiKey

# Read process-local metrics.
Invoke-RestMethod http://localhost:8080/api/metrics
```

- `GET /api/test` requires `X-API-Key`. Missing and invalid keys return `401`.
- `POST /api/keys` requires a valid key and returns a newly generated key once.
- `POST /api/keys/rotate` returns a replacement key and invalidates the submitted key.
- `GET /api/metrics` returns process-local total, accepted, rejected, unauthorized, rate-limited, and unavailable counts, latency totals/average, and configured rate-limit capacity/refill period. It is not API-key protected.
- `GET /dashboard.html` serves the live operations dashboard. It polls `/api/metrics` every three seconds and can send one test request to show the actual per-key `RateLimit-*` headers. The key entered into the dashboard is not saved in browser storage.

The default token bucket accepts 10 requests per minute per API key and refills continuously. Configure it with `GATEKEEPER_RATE_LIMIT_CAPACITY` and `GATEKEEPER_RATE_LIMIT_REFILL_PERIOD_SECONDS`. Redis evaluates refill, check, and decrement in one Lua script, so concurrent requests and multiple application instances cannot consume the same token. Inactive entries expire after the configured refill interval. A blocked request returns `429` with `Retry-After`, `RateLimit-Limit`, `RateLimit-Remaining`, and `RateLimit-Reset` headers. If Redis is unavailable, protected requests fail closed with `503` and a `rate_limiter_unavailable` error.

## Tests

```powershell
$settings = ConvertFrom-StringData (Get-Content -Raw .env)
$env:GATEKEEPER_REDIS_PASSWORD = $settings['GATEKEEPER_REDIS_PASSWORD']
$env:JAVA_HOME = 'C:\Program Files\Java\jdk-24'
.\mvnw.cmd test
```

Automated integration tests use an in-memory H2 database and the Compose Redis service. They cover API key persistence across application-context restart, normal rate limiting and refill, independent buckets, simultaneous requests, two service instances sharing one bucket, Redis expiration, and fail-closed behavior when Redis is unreachable. Run `scripts/verify-redis.ps1` for live Redis restart and outage/recovery checks. API keys are stored as unique 64-character SHA-256 hashes with a database unique index. Runtime settings use `GATEKEEPER_DB_URL`, `GATEKEEPER_DB_USERNAME`, `GATEKEEPER_DB_PASSWORD`, `GATEKEEPER_REDIS_HOST`, `GATEKEEPER_REDIS_PORT`, and `GATEKEEPER_REDIS_PASSWORD`.

Latest verification after adding the dashboard: **18 tests passed, 0 failures, 0 errors** (`mvnw.cmd test`, Java 24.0.2).

## Configuration

Default rate limit settings are in `src/main/resources/application.properties`. The runtime database uses MySQL; tests override it with H2 in `src/test/resources/application.properties`. Redis uses the official `redis:7.4-alpine` image in Compose.

## Performance benchmark

Run the full repeatable Grafana k6 scenario suite from PowerShell:

```powershell
.\scripts\run-benchmark.ps1
```

The script uses pinned Grafana k6 and Nginx Docker images, starts Gatekeeper on port 8081 and (for the two-instance runs) port 8082, then routes load through Nginx on port 8083. It runs three scenarios at 10, 50, and 100 virtual users, with 10-second duration and three repetitions per point. Both topologies run sequentially on the same machine against the existing MySQL and Redis Compose services.

- Scenario A uses valid keys and raises the rate limit to 1,000,000 requests/minute to measure accepted traffic without expected throttling.
- Scenario B uses valid keys and the normal 10/minute limit. It records HTTP 200, HTTP 429, and the latency distribution for 429 responses. In the two-instance topology, a direct probe consumes one key's bucket through instance one and verifies instance two returns 429.
- Scenario C measures valid, invalid, and missing keys in separate cases. Expected 401 and 429 outcomes are not counted as unexpected HTTP errors. Transport timeouts are reported separately.

For two-instance runs, Nginx round-robins requests to both Gatekeeper processes. The runner checks each process's local request metrics and probes that a bucket consumed through one instance is rejected by the other. The three-scenario, three-repetition suite is recorded under `benchmark-results/v3/`; its 90 runs had 46 transport timeouts, 0 unexpected HTTP responses, and expected 401/429 results were classified separately.

The latest final controlled run is generated with `scripts/run-final-benchmark.ps1`. It measures valid-key normal traffic for 20 seconds at 10, 50, and 100 VUs against one and two instances, with a 1,000,000/min limit to avoid throttling. It uses one run per point (not medians), the same local MySQL/Redis services, and the same host throughout:

| Topology | VUs | Requests/sec | Avg ms | p95 ms | p99 ms | HTTP 200 | HTTP 429 | Timeouts |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Single | 10 | 585.42 | 16.69 | 25.10 | 47.05 | 11,715 | 0 | 0 |
| Single | 50 | 654.60 | 75.07 | 154.12 | 218.40 | 13,133 | 0 | 6 |
| Single | 100 | 519.73 | 190.16 | 383.12 | 553.27 | 10,470 | 0 | 0 |
| Two instances | 10 | 509.62 | 19.24 | 31.33 | 82.98 | 10,198 | 0 | 0 |
| Two instances | 50 | 589.62 | 83.08 | 158.52 | 215.18 | 11,823 | 0 | 0 |
| Two instances | 100 | 397.08 | 171.94 | 357.61 | 499.78 | 11,657 | 0 | 4 |

That controlled run recorded **10 transport timeouts and 0 unexpected HTTP responses**. The two-instance request deltas were balanced across both app processes. k6, Nginx, Gatekeeper, MySQL, and Redis shared one Windows 11 host (Core i5-13420H, 12 logical processors, 15.7 GiB RAM; Java 24.0.2), so these measurements do not isolate the source of latency or timeouts. The raw JSON and Markdown report are in the timestamped `benchmark-results/final-*` directory. API keys are not written to reports or k6 logs.

All benchmark data are host-specific measurements, not performance guarantees. The request timeout remains 10 seconds; changing it would alter timeout classification rather than address a demonstrated backend fault.
