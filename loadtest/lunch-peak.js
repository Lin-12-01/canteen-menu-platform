// k6 load test that mimics the canteen's scheduled LUNCH PEAK (variant: scheduled-peaks).
//   docker run --rm -i -e BASE_URL=https://<LB_IP> grafana/k6 run - <loadtest/lunch-peak.js
// Shape: quiet morning -> students rush in at 12:00 -> long plateau -> back to quiet.
// While it runs:  kubectl -n canteen get hpa -w   and   kubectl get nodes -w
import http from 'k6/http';
import { check, sleep } from 'k6';

const BASE = __ENV.BASE_URL || 'https://127.0.0.1';

export const options = {
  insecureSkipTLSVerify: true, // self-signed LB certificate (ADR-0005)
  scenarios: {
    lunch: {
      executor: 'ramping-vus',
      startVUs: 1,
      stages: [
        { duration: '1m', target: 5 },   // 11:30 — a few early visitors
        { duration: '2m', target: 60 },  // 12:00 — the bell rings
        { duration: '6m', target: 60 },  // lunch plateau -> HPA + node autoscaler
        { duration: '2m', target: 5 },   // 14:00 — back to class
        { duration: '4m', target: 5 },   // watch scale-in (HPA 5-min stabilization)
      ],
      gracefulRampDown: '30s',
    },
  },
  thresholds: {
    http_req_failed: ['rate<0.01'],     // < 1 % errors
    http_req_duration: ['p(95)<800'],   // p95 < 800 ms through the LB
  },
};

export default function () {
  const r = Math.random();
  let res;
  if (r < 0.75) {
    res = http.get(`${BASE}/api/items?limit=50`, { tags: { name: 'menu' } }); // read today's menu
  } else if (r < 0.95) {
    res = http.get(`${BASE}/`, { tags: { name: 'home' } });
  } else {
    res = http.get(`${BASE}/info`, { tags: { name: 'info' } });
  }
  check(res, { 'status 200': (x) => x.status === 200 });
  sleep(0.2 + Math.random() * 0.3);
}
