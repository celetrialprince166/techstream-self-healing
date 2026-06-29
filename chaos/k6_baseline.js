/**
 * k6 baseline load test — establishes a normal traffic profile before chaos injection.
 *
 * Purpose: prove < 5% error rate at 50 virtual users sustained for 60 seconds.
 * The chaos script is expected to breach this baseline; the self-healing remediation
 * brings it back. MTTR is measured as the time from breach to recovery.
 *
 * Run:
 *   k6 run --env ALB_URL=http://<alb-dns> chaos/k6_baseline.js
 *
 * Results are written to chaos/k6_baseline_results.json for archiving.
 */
import http from 'k6/http';
import { check, sleep } from 'k6';
import { Rate, Trend } from 'k6/metrics';

const errorRate = new Rate('error_rate');
const latency   = new Trend('response_latency_ms');

export const options = {
  stages: [
    { duration: '30s', target: 10  },  // ramp up
    { duration: '60s', target: 50  },  // hold at 50 VUs — target baseline load
    { duration: '30s', target: 50  },  // sustain for measurement window
    { duration: '15s', target: 0   },  // ramp down
  ],
  thresholds: {
    // Hard gates: CI fails if these are breached during the baseline run.
    http_req_duration: ['p(95)<500'],   // p95 latency < 500 ms
    error_rate:        ['rate<0.05'],   // < 5 % error rate  (the chaos breach threshold)
    http_req_failed:   ['rate<0.05'],   // same gate via k6 built-in
  },
};

const BASE_URL = __ENV.ALB_URL || 'http://localhost:8000';

export default function () {
  // ── 1. Health endpoint ─────────────────────────────────────────────────────
  const healthRes = http.get(`${BASE_URL}/api/health/`, {
    tags: { endpoint: 'health' },
  });
  const healthOk = check(healthRes, {
    'health: status 200': (r) => r.status === 200,
  });
  errorRate.add(!healthOk);
  latency.add(healthRes.timings.duration);

  // ── 2. App root ────────────────────────────────────────────────────────────
  const appRes = http.get(`${BASE_URL}/`, {
    tags: { endpoint: 'root' },
  });
  const appOk = check(appRes, {
    'root: status 200 or 301': (r) => r.status === 200 || r.status === 301,
    'root: p99 < 1s':          (r) => r.timings.duration < 1000,
  });
  errorRate.add(appRes.status >= 500);
  latency.add(appRes.timings.duration);

  // ── 3. API listings (read-only, unauthenticated endpoints) ─────────────────
  const matchesRes = http.get(`${BASE_URL}/api/matches/`, {
    tags: { endpoint: 'matches_list' },
  });
  check(matchesRes, {
    'matches: not 5xx': (r) => r.status < 500,
  });
  errorRate.add(matchesRes.status >= 500);
  latency.add(matchesRes.timings.duration);

  sleep(1);
}

/**
 * handleSummary writes a machine-readable results file alongside the script.
 * The Phase 4 MTTR measurement script reads this file to establish pre-chaos
 * error-rate and p95 baselines.
 */
export function handleSummary(data) {
  // Surface key metrics to stdout for quick inspection in CI logs.
  const metrics = data.metrics || {};
  const errRate  = metrics.error_rate ? metrics.error_rate.values.rate  : 'n/a';
  const p95      = metrics.http_req_duration
    ? metrics.http_req_duration.values['p(95)']
    : 'n/a';
  console.log(`[baseline] error_rate=${errRate}  p95_latency_ms=${p95}`);

  return {
    'chaos/k6_baseline_results.json': JSON.stringify(data, null, 2),
    stdout: '\n=== k6 baseline complete — results saved to chaos/k6_baseline_results.json ===\n',
  };
}
