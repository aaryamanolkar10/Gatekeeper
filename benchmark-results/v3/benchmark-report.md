# Gatekeeper k6 benchmark v2

Captured: 2026-12-25T19:36:21.7265181+05:30
Machine: Microsoft Windows 11 Home Single Language; 13th Gen Intel(R) Core(TM) i5-13420H; 12 logical processors; 15.7 GiB RAM; Java "24.0.2"
Services: MySQL mysql:8.4 with persistent volume; Redis redis:7.4-alpine, authenticated, no RDB/AOF; load balancer nginx:1.31.11-alpine round-robin.
Each k6 run lasted 10s, repeated 3 times at each listed VU level. All cases used the same machine and ran sequentially.
Normal and authentication scenarios used a 1,000,000/min per-key limit. Rate-limit scenarios used the configured 10/min limit.
HTTP 401 and 429 are expected only for their designated authentication and rate-limit cases. Unexpected HTTP statuses exclude transport timeouts, which are reported separately.

## Scenario A: normal API performance

| Topology | VUs | Median req/s | Avg ms | p95 ms | p99 ms | HTTP 200 | 401 | 429 | Timeouts |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| two | 10 | 416.96 | 23.65 | 31.86 | 51.35 | 4,174 | 0 | 0 | 0 |
| two | 50 | 475.86 | 103.93 | 149.28 | 181.16 | 4,806 | 0 | 0 | 0 |
| two | 100 | 494.98 | 199.12 | 314.99 | 497.21 | 5,032 | 0 | 0 | 0 |
| single | 10 | 450.53 | 21.92 | 31.29 | 50.73 | 4,509 | 0 | 0 | 0 |
| single | 50 | 481.47 | 102.90 | 153.99 | 195.96 | 4,851 | 0 | 0 | 0 |
| single | 100 | 445.14 | 220.85 | 312.20 | 435.59 | 4,520 | 0 | 0 | 0 |

## Scenario B: rate-limiting performance

| Topology | VUs | Median req/s | Avg ms | p95 ms | p99 ms | 200 | 429 | Rejection avg ms | Rejection p95 ms | Rejection p99 ms | Timeouts |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| two | 10 | 406.66 | 24.21 | 38.98 | 58.51 | 11 | 4,067 | 24.09 | 38.64 | 54.60 | 0 |
| two | 50 | 499.53 | 98.85 | 147.61 | 187.96 | 11 | 5,024 | 98.87 | 147.31 | 188.02 | 0 |
| two | 100 | 485.60 | 203.28 | 296.17 | 358.45 | 11 | 4,922 | 203.47 | 296.20 | 358.45 | 0 |
| single | 10 | 495.51 | 19.90 | 28.98 | 47.37 | 11 | 4,953 | 19.84 | 28.74 | 45.36 | 0 |
| single | 50 | 528.41 | 93.35 | 143.07 | 180.03 | 11 | 5,331 | 93.34 | 143.10 | 180.09 | 0 |
| single | 100 | 520.27 | 188.64 | 319.74 | 376.29 | 11 | 5,265 | 188.71 | 319.89 | 376.29 | 0 |

## Scenario C: authentication performance

| Auth case | Topology | VUs | Median req/s | Avg ms | p95 ms | p99 ms | HTTP 200 | HTTP 401 | Unexpected HTTP | Timeouts |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| valid | two | 100 | 460.23 | 213.99 | 286.75 | 378.60 | 4,689 | 0 | 0 | 0 |
| invalid | two | 10 | 703.79 | 13.95 | 19.81 | 30.89 | 0 | 7,040 | 0 | 0 |
| valid | two | 10 | 372.25 | 26.52 | 37.41 | 52.36 | 3,729 | 0 | 0 | 0 |
| valid | two | 50 | 468.93 | 105.10 | 149.78 | 181.53 | 4,726 | 0 | 0 | 0 |
| invalid | two | 50 | 1,033.01 | 47.74 | 72.08 | 99.14 | 0 | 10,359 | 0 | 0 |
| missing | two | 50 | 935.05 | 52.68 | 79.99 | 110.94 | 0 | 9,753 | 0 | 0 |
| missing | two | 100 | 986.55 | 99.57 | 155.36 | 191.16 | 0 | 10,092 | 0 | 0 |
| invalid | two | 100 | 879.37 | 111.79 | 185.09 | 288.30 | 0 | 8,870 | 0 | 0 |
| missing | two | 10 | 747.03 | 13.12 | 20.03 | 29.21 | 0 | 7,477 | 0 | 0 |
| valid | single | 100 | 548.08 | 178.80 | 351.10 | 498.08 | 5,579 | 0 | 0 | 0 |
| invalid | single | 10 | 677.36 | 14.45 | 26.50 | 38.52 | 0 | 6,783 | 0 | 0 |
| valid | single | 10 | 307.13 | 32.21 | 34.17 | 47.93 | 3,973 | 0 | 0 | 0 |
| valid | single | 50 | 470.53 | 105.14 | 157.85 | 193.56 | 4,745 | 0 | 0 | 0 |
| invalid | single | 50 | 870.65 | 56.76 | 92.27 | 126.54 | 0 | 8,735 | 0 | 0 |
| missing | single | 50 | 571.32 | 55.03 | 78.75 | 107.54 | 0 | 10,046 | 0 | 6 |
| missing | single | 100 | 927.24 | 105.94 | 180.11 | 228.51 | 0 | 9,377 | 0 | 0 |
| invalid | single | 100 | 769.22 | 128.16 | 230.10 | 320.31 | 0 | 7,755 | 0 | 0 |
| missing | single | 10 | 940.90 | 10.40 | 17.84 | 29.07 | 0 | 9,417 | 0 | 0 |

Two-instance traffic verification: True. Each run recorded local request deltas for both instances. Shared bucket probe: True (10 HTTP 200 through instance one, then HTTP 429 through instance two).
Validation: False.

Validation observations:
- single-normal-100vu-r1-20261225-193759: transport timeouts=9.
- single-authentication-valid-10vu-r3-20261225-194137: transport timeouts=5.
- single-authentication-invalid-100vu-r3-20261225-194503: transport timeouts=6.
- single-authentication-missing-50vu-r1-20261225-194627: transport timeouts=14.
- single-authentication-missing-50vu-r2-20261225-194643: transport timeouts=6.
- two-authentication-missing-50vu-r3-20261225-200026: transport timeouts=3.
- two-authentication-missing-100vu-r3-20261225-200110: transport timeouts=3.

Raw k6 aggregate JSON summaries are saved in `raw/`; normalized per-run JSON files are in `runs/`. Each median uses three measured repetitions. No raw API keys are included in the reports.
