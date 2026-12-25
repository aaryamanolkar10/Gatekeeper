import http from 'k6/http';
import { Counter, Rate, Trend } from 'k6/metrics';

const status200 = new Counter('status_200');
const status401 = new Counter('status_401');
const status429 = new Counter('status_429');
const status503 = new Counter('status_503');
const otherHttp = new Counter('other_http_status');
const transportTimeouts = new Counter('transport_timeouts');
const unexpectedHttpErrors = new Counter('unexpected_http_errors');
const unexpectedHttpErrorRate = new Rate('unexpected_http_error_rate');
const rejectionLatency = new Trend('rate_limit_rejection_latency', true);

const target = __ENV.TARGET_URL || 'http://host.docker.internal:8083';
const scenario = __ENV.SCENARIO || 'normal';
const authCase = __ENV.AUTH_CASE || 'valid';
const apiKey = __ENV.GATEKEEPER_API_KEY;
const vus = Number(__ENV.VUS || 10);
const duration = __ENV.DURATION || '10s';

export const options = {
  vus,
  duration,
  summaryTrendStats: ['avg', 'p(95)', 'p(99)'],
};

function expectedStatuses() {
  if (scenario === 'rate-limit') return [200, 429];
  if (scenario === 'authentication' && authCase !== 'valid') return [401];
  return [200];
}

function countStatus(status, responseDuration) {
  if (status === 200) status200.add(1);
  else if (status === 401) status401.add(1);
  else if (status === 429) {
    status429.add(1);
    rejectionLatency.add(responseDuration);
  } else if (status === 503) status503.add(1);
  else if (status === 0) transportTimeouts.add(1);
  else otherHttp.add(1);

  const unexpected = status !== 0 && !expectedStatuses().includes(status);
  if (unexpected) unexpectedHttpErrors.add(1);
  if (status !== 0) unexpectedHttpErrorRate.add(unexpected);
}

export default function () {
  if (!apiKey) throw new Error('GATEKEEPER_API_KEY must be set');
  const headers = { 'User-Agent': 'gatekeeper-k6-benchmark/2.0' };
  if (scenario !== 'authentication' || authCase === 'valid') {
    headers['X-API-Key'] = scenario === 'authentication' && authCase === 'invalid'
      ? 'invalid-benchmark-key'
      : apiKey;
  }

  const response = http.get(`${target}/api/test`, {
    headers,
    tags: { benchmark_scenario: scenario, auth_case: authCase },
    timeout: '10s',
  });
  countStatus(response.status, response.timings.duration);
}

export function handleSummary(data) {
  const values = (name) => data.metrics[name]?.values || {};
  const count = (name) => values(name).count || 0;
  const requestMetric = values('http_reqs');
  const durationMetric = values('http_req_duration');
  const rejectedMetric = values('rate_limit_rejection_latency');
  const report = {
    runId: __ENV.RUN_ID || 'unlabeled',
    scenario,
    authCase,
    topology: __ENV.TOPOLOGY || 'single',
    virtualUsers: vus,
    duration,
    repetition: Number(__ENV.REPETITION || 1),
    requestCount: requestMetric.count || 0,
    requestsPerSecond: requestMetric.rate || 0,
    latencyMs: {
      average: durationMetric.avg || 0,
      p95: durationMetric['p(95)'] || 0,
      p99: durationMetric['p(99)'] || 0,
    },
    rateLimitRejectionLatencyMs: {
      count: rejectedMetric.count || 0,
      average: rejectedMetric.avg || 0,
      p95: rejectedMetric['p(95)'] || 0,
      p99: rejectedMetric['p(99)'] || 0,
    },
    responseCounts: {
      http200: count('status_200'),
      http401: count('status_401'),
      http429: count('status_429'),
      http503: count('status_503'),
      otherHttp: count('other_http_status'),
    },
    transportTimeoutCount: count('transport_timeouts'),
    unexpectedHttpErrorCount: count('unexpected_http_errors'),
    unexpectedHttpErrorRatePercent: (values('unexpected_http_error_rate').rate || 0) * 100,
    rawSummaryFile: __ENV.RAW_SUMMARY_PATH || '',
  };

  return {
    [__ENV.RAW_SUMMARY_PATH || '/work/benchmark-results/v2/raw/unlabeled.json']:
      JSON.stringify(data, null, 2),
    [__ENV.RUN_REPORT_PATH || '/work/benchmark-results/v2/runs/unlabeled.json']:
      JSON.stringify(report, null, 2),
  };
}
