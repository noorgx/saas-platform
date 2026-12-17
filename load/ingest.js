// Load test for the Rust ingest hot path: steady high-rate event ingestion with a real API key.
// The key and quota are prepared by scripts/loadtest.sh before this runs.
import http from 'k6/http';
import { check } from 'k6';

const ING = __ENV.INGEST || 'http://ingest:8080';
const KEY = __ENV.API_KEY;

export const options = {
  scenarios: { ingest: { executor: 'constant-arrival-rate', rate: Number(__ENV.RATE || 2000), timeUnit: '1s', duration: __ENV.DURATION || '60s', preAllocatedVUs: 100, maxVUs: 800 } },
  thresholds: { http_req_failed: ['rate<0.01'], http_req_duration: ['p(95)<50'] },
  summaryTrendStats: ['med', 'p(95)', 'p(99)', 'max'],
};

export default function () {
  const r = http.post(`${ING}/v1/events`, JSON.stringify({ type: 'api_call', payload: { ts: Date.now() } }), {
    headers: { Authorization: `Bearer ${KEY}`, 'Content-Type': 'application/json' },
  });
  check(r, { '202': (x) => x.status === 202 });
}
