import http from 'k6/http';
import { check } from 'k6';

const baseUrl = (__ENV.WHATTOEAT_BASE_URL || 'http://127.0.0.1:8081').replace(/\/+$/, '');
const terms = ['해운', '수영', '강남', '원주', 'Cafe Central', '123-4'];

export const options = {
  vus: 5,
  duration: '20s',
  thresholds: {
    http_req_failed: ['rate==0'],
    checks: ['rate==1'],
  },
};

export default function () {
  const term = terms[__ITER % terms.length];
  const response = http.get(
    `${baseUrl}/api/v1/restaurants/search?address=${encodeURIComponent(term)}`,
    { tags: { name: 'address-search' } },
  );
  check(response, { 'address search 200': (r) => r.status === 200 });
}
