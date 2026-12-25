# Gatekeeper final controlled benchmark

Captured: 2026-12-25T20:14:20.6300686+05:30
Machine: Microsoft Windows 11 Home Single Language; 13th Gen Intel(R) Core(TM) i5-13420H; 12 logical processors; 15.7 GiB RAM; Java "24.0.2"
Scenario: valid API keys, configured limit raised to 1000000/min, 20s per point; single and two app instances behind Nginx.
The same machine and MySQL/Redis services were used sequentially. One measured run per VU/topology point; these are not medians.
Unexpected HTTP responses: 0. Transport timeouts: 10. Request timeout remains 10s and all timeouts are reported.

| Topology | VUs | Requests/sec | Avg ms | p95 ms | p99 ms | HTTP 200 | HTTP 429 | Timeouts | App 1 requests | App 2 requests |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| single | 10 | 585.42 | 16.69 | 25.10 | 47.05 | 11715 | 0 | 0 | 11716 | 0 |
| single | 50 | 654.60 | 75.07 | 154.12 | 218.40 | 13133 | 0 | 6 | 13134 | 0 |
| single | 100 | 519.73 | 190.16 | 383.12 | 553.27 | 10470 | 0 | 0 | 10471 | 0 |
| two | 10 | 509.62 | 19.24 | 31.33 | 82.98 | 10198 | 0 | 0 | 5098 | 5102 |
| two | 50 | 589.62 | 83.08 | 158.52 | 215.18 | 11823 | 0 | 0 | 5913 | 5912 |
| two | 100 | 397.08 | 171.94 | 357.61 | 499.78 | 11657 | 0 | 4 | 5829 | 5830 |

Interpretation: compare these local results as one controlled snapshot only. k6, Nginx, Gatekeeper, MySQL and Redis share this host, so this test does not isolate which component contributes to latency or timeouts.
