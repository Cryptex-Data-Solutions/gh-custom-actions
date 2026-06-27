// deploy-version-poll — poll a URL until it reports the expected version, or fail on timeout.
//
// Use to gate a deploy: after a Fargate/ECS service is updated, block until the new
// version is actually serving (success) or the timeout elapses (fail -> rollback).
//
// Env (from action.yml):
//   URL, CHECK_TYPE(body|header), CHECK_VALUE, EXPECTED_VERSION, INTERVAL, TIMEOUT, CONSECUTIVE
//
//   body   : CHECK_VALUE is a dot-path JSON key (e.g. "version", "data.version");
//            if the body isn't JSON or the key is missing, CHECK_VALUE is used as a regex
//            (capture group 1 if present, else the whole match).
//   header : CHECK_VALUE is the response header name (e.g. "x-version-num").
//
// Robustness: connection errors and non-2xx responses (cold start) count as "not ready"
// and keep polling — only the timeout fails the step. A stale/old version resets the
// consecutive-match streak, so a rolling deploy can't false-positive on a draining task.

import fs from 'node:fs';

const URL_ = process.env.URL;
const CHECK_TYPE = (process.env.CHECK_TYPE || 'body').toLowerCase();
const CHECK_VALUE = process.env.CHECK_VALUE;
const EXPECTED = (process.env.EXPECTED_VERSION || '').trim();
const INTERVAL = Math.max(1, Number(process.env.INTERVAL || '10'));
const TIMEOUT = Math.max(1, Number(process.env.TIMEOUT || '300'));
const CONSECUTIVE = Math.max(1, Number(process.env.CONSECUTIVE || '1'));

if (!URL_ || !CHECK_VALUE || !EXPECTED) {
  console.error('Missing required input: url, check_value, and expected_version are all required.');
  process.exit(1);
}

const sleep = ms => new Promise(r => setTimeout(r, ms));

function extractFromBody(text) {
  // 1) JSON dot-path
  try {
    const json = JSON.parse(text);
    const val = CHECK_VALUE.split('.').reduce((o, k) => (o == null ? o : o[k]), json);
    if (val != null) return String(val).trim();
  } catch { /* not JSON — fall through to regex */ }
  // 2) regex against the raw body
  try {
    const m = text.match(new RegExp(CHECK_VALUE));
    if (m) return (m[1] ?? m[0]).trim();
  } catch { /* invalid regex */ }
  return null;
}

async function probe() {
  const ctrl = new AbortController();
  const t = setTimeout(() => ctrl.abort(), INTERVAL * 1000);
  try {
    const res = await fetch(URL_, { signal: ctrl.signal, redirect: 'follow' });
    if (CHECK_TYPE === 'header') return (res.headers.get(CHECK_VALUE) || '').trim() || null;
    if (!res.ok) return null;                      // 5xx/4xx during boot -> not ready
    return extractFromBody(await res.text());
  } catch {
    return null;                                   // connection refused / aborted -> not ready
  } finally {
    clearTimeout(t);
  }
}

function setOutput(k, v) {
  if (process.env.GITHUB_OUTPUT) fs.appendFileSync(process.env.GITHUB_OUTPUT, `${k}=${v}\n`);
}

const start = Date.now();
const elapsed = () => Math.round((Date.now() - start) / 1000);
let streak = 0, observed = null;

console.log(`Polling ${URL_} for "${EXPECTED}" via ${CHECK_TYPE}:${CHECK_VALUE} — every ${INTERVAL}s, timeout ${TIMEOUT}s, need ${CONSECUTIVE} in a row`);

while (true) {
  observed = await probe();
  if (observed === EXPECTED) {
    streak++;
    console.log(`  [${elapsed()}s] ${observed} ✓ (${streak}/${CONSECUTIVE})`);
    if (streak >= CONSECUTIVE) {
      setOutput('matched', 'true');
      setOutput('observed_version', observed);
      setOutput('elapsed', elapsed());
      console.log(`Deployed version ${EXPECTED} confirmed after ${elapsed()}s.`);
      process.exit(0);
    }
  } else {
    if (streak > 0) console.log(`  [${elapsed()}s] ${observed ?? '(no response)'} — streak reset`);
    else console.log(`  [${elapsed()}s] ${observed ?? '(no response)'}`);
    streak = 0;
  }

  if ((Date.now() - start) + INTERVAL * 1000 > TIMEOUT * 1000) {
    setOutput('matched', 'false');
    setOutput('observed_version', observed ?? '');
    setOutput('elapsed', elapsed());
    console.error(`Timed out after ${TIMEOUT}s waiting for "${EXPECTED}". Last observed: ${observed ?? '(no response)'}.`);
    process.exit(1);
  }
  await sleep(INTERVAL * 1000);
}
