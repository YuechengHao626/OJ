import http from 'k6/http';
import exec from 'k6/execution';
import { check, sleep } from 'k6';
import { Rate, Trend } from 'k6/metrics';

const baseURL = __ENV.BASE_URL;
const testPassword = __ENV.TEST_PASSWORD;
const users = Number(__ENV.USERS || 1000);
const waitSeconds = Number(__ENV.WAIT_SECONDS || 600);
const code = "print('even' if int(input()) % 2 == 0 else 'odd')";

if (!baseURL || !testPassword) {
  throw new Error('Set BASE_URL and TEST_PASSWORD before running this test');
}
if (!Number.isInteger(users) || users < 1 || users > 1000) {
  throw new Error('USERS must be an integer between 1 and 1000');
}

const accepted = new Rate('submission_accepted');
const completed = new Rate('submission_completed');
const endToEnd = new Trend('submission_end_to_end_ms', true);
const startOffset = new Trend('submission_start_offset_ms', true);

export const options = {
  setupTimeout: '15m',
  scenarios: {
    submit_burst: {
      executor: 'per-vu-iterations',
      vus: users,
      iterations: 1,
      maxDuration: `${Math.ceil(waitSeconds / 60) + 2}m`,
      gracefulStop: '30s',
    },
  },
  thresholds: {
    submission_accepted: ['rate>0.99'],
    submission_completed: ['rate>0.99'],
    'http_req_duration{phase:submit}': ['p(95)<5000'],
    dropped_iterations: ['count==0'],
  },
};

function batchRequests(requests) {
  return http.batch(requests.map(({ url, body }) => ({
    method: 'POST',
    url: `${baseURL}${url}`,
    body: JSON.stringify(body),
    params: {
      headers: { 'Content-Type': 'application/json' },
      tags: { phase: 'setup' },
      timeout: '30s',
    },
  })));
}

function retrySetupRequest(request, validStatus, label) {
  for (let attempt = 1; attempt <= 3; attempt++) {
    const response = batchRequests([request])[0];
    if (validStatus(response)) return response;
    if (attempt === 3 || response.status < 500) {
      throw new Error(`${label} failed for ${request.body.username}: HTTP ${response.status}`);
    }
    console.warn(`${label} retry ${attempt} for ${request.body.username}: HTTP ${response.status}`);
    sleep(attempt);
  }
}

export function setup() {
  const runID = (__ENV.RUN_ID || Date.now().toString(36)).replace(/[^a-z0-9]/g, '').slice(-8);
  const names = Array.from({ length: users }, (_, index) => `k6${runID}${String(index).padStart(4, '0')}`);
  const tokens = [];

  // Account creation and login happen before the measured submission burst.
  for (let offset = 0; offset < users; offset += 20) {
    const batch = names.slice(offset, offset + 20);
    const registrationRequests = batch.map(username => ({
      url: '/api/v1/register', body: { username, password: testPassword },
    }));
    const registrations = batchRequests(registrationRequests);
    for (let i = 0; i < registrations.length; i++) {
      if (registrations[i].status !== 201 && registrations[i].status !== 409) {
        retrySetupRequest(registrationRequests[i], response => response.status === 201 || response.status === 409, 'Registration');
      }
    }
    const loginRequests = batch.map(username => ({
      url: '/api/v1/login', body: { username, password: testPassword },
    }));
    const logins = batchRequests(loginRequests);
    for (let i = 0; i < logins.length; i++) {
      let login = logins[i];
      if (login.status !== 200 || !login.cookies.access_token?.[0]) {
        login = retrySetupRequest(loginRequests[i], response => response.status === 200 && !!response.cookies.access_token?.[0], 'Login');
      }
      const cookie = login.cookies.access_token;
      tokens.push(cookie[0].value);
    }
  }
  console.log(`Prepared ${tokens.length} users for run ${runID}`);
  return { tokens, readyAt: Date.now(), runID };
}

export default function (data) {
  const index = exec.vu.idInTest - 1;
  const token = data.tokens[index];
  const headers = { 'Content-Type': 'application/json', Cookie: `access_token=${token}` };
  const started = Date.now();
  startOffset.add(started - data.readyAt);

  const response = http.post(`${baseURL}/api/v1/judge`, JSON.stringify({
    problem_id: '1', code,
  }), { headers, tags: { phase: 'submit' }, timeout: '30s' });

  let submissionID;
  try { submissionID = response.json('submission_id'); } catch (_) { /* recorded below */ }
  const success = response.status === 201 && !!submissionID;
  accepted.add(success);
  if (!success) {
    completed.add(false);
    return;
  }

  // Result queries verify the asynchronous pipeline. The browser UI uses SSE.
  while (Date.now() - started < waitSeconds * 1000) {
    sleep(10);
    const result = http.get(`${baseURL}/api/v1/judge?submission_id=${submissionID}`, {
      headers, tags: { phase: 'result' }, timeout: '15s',
    });
    if (result.status !== 200) continue;
    const state = result.json('result');
    if (state !== 'pending') {
      completed.add(state === 'ok');
      endToEnd.add(Date.now() - started);
      return;
    }
  }
  completed.add(false);
}

export function teardown(data) {
  console.log(`Finished run ${data.runID}; account prefix k6${data.runID}`);
}
