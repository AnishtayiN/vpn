// Phase-1 regression tests: run with `node cloudflare/tests/phase1.test.mjs`
import worker from '../license-worker.js';
let fails = 0;
const ok = (name, cond) => { console.log((cond ? 'PASS' : 'FAIL') + ' ' + name); if (!cond) fails++; };
function mockEnv(seed = {}) {
  const store = new Map(Object.entries(seed));
  return {
    ADMIN_ID: '111', BOT_USERNAME: 'VoidRauBot', BOT_TOKEN: 'test',
    LICENSES: {
      get: async (k) => store.has(k) ? store.get(k) : null,
      put: async (k, v) => { store.set(k, v); },
      delete: async (k) => { store.delete(k); },
    }, _store: store,
  };
}
const now = Math.floor(Date.now() / 1000);
const paidLic = JSON.stringify({ key: 'VDRV-AAAA-BBBB-CCCC', telegramId: '222', plan: 'paid', days: 30, issuedAt: now, expiresAt: now + 86400 * 10, maxUsers: 1, sessions: [] });

// 1.1 paid key never returned by /api/trial
{
  const env = mockEnv({ 'user:222': 'VDRV-AAAA-BBBB-CCCC', 'lic:VDRV-AAAA-BBBB-CCCC': paidLic });
  const r = await worker.fetch(new Request('https://x/api/trial', { method: 'POST', body: JSON.stringify({ telegramId: '222' }) }), env, {});
  const j = await r.json();
  ok('trial does not leak paid key', j.alreadyPaid === true && !('key' in j));
}
// 1.1 trial token enforced when presented / required
{
  const env = mockEnv({ 'trialtoken:333': 'secret-token' }); env.REQUIRE_TRIAL_TOKEN = '1';
  const bad = await worker.fetch(new Request('https://x/api/trial', { method: 'POST', body: JSON.stringify({ telegramId: '333' }) }), env, {});
  ok('trial without token rejected when required', bad.status === 403);
  const good = await worker.fetch(new Request('https://x/api/trial', { method: 'POST', body: JSON.stringify({ telegramId: '333', trialToken: 'secret-token' }) }), env, {});
  const gj = await good.json();
  ok('trial with bot token issued', gj.ok === true && typeof gj.key === 'string');
  ok('trial token consumed', !env._store.has('trialtoken:333'));
}
// 1.2 webhook fail-closed without secret, and with wrong secret
{
  const env = mockEnv();
  const r = await worker.fetch(new Request('https://x/webhook', { method: 'POST', body: '{"update_id":1}' }), env, {});
  ok('forged webhook rejected without configured secret', r.status === 403);
  const env2 = mockEnv({ 'set:whsecret': 's3cret' });
  const r2 = await worker.fetch(new Request('https://x/webhook', { method: 'POST', headers: { 'x-telegram-bot-api-secret-token': 'wrong' }, body: '{"update_id":1}' }), env2, {});
  ok('forged webhook rejected with wrong secret', r2.status === 403);
}
// 1.6 legacy deviceId rejected; lowercase key normalized
{
  const env = mockEnv({ 'lic:VDRV-AAAA-BBBB-CCCC': paidLic });
  const r = await worker.fetch(new Request('https://x/api/license?key=vdrv-aaaa-bbbb-cccc&deviceId=legacy'), env, {});
  ok('legacy deviceId rejected', r.status === 400);
  const r2 = await worker.fetch(new Request('https://x/api/license?key=vdrv-aaaa-bbbb-cccc'), env, {});
  const j2 = await r2.json();
  ok('lowercase key normalized + legacy counts-only', j2.ok === true && Array.isArray(j2.sessions) && j2.sessions.length === 0);
}
// corrupt KV record quarantined, not 500
{
  const env = mockEnv({ 'lic:VDRV-XXXX-YYYY-ZZZZ': '{not json' });
  const r = await worker.fetch(new Request('https://x/api/license?key=VDRV-XXXX-YYYY-ZZZZ'), env, {});
  ok('corrupt record -> 404 + quarantine', r.status === 404 && env._store.has('quarantine:lic:VDRV-XXXX-YYYY-ZZZZ'));
}
// /setup gated
{
  const env = mockEnv({ 'set:diagkey': 'dk' });
  const r = await worker.fetch(new Request('https://x/setup'), env, {});
  ok('/setup without diag key forbidden', r.status === 403);
}
// 3.6 licence key via POST body / header; legacy GET still works
{
  const env = mockEnv({ 'lic:VDRV-AAAA-BBBB-CCCC': paidLic });
  const r = await worker.fetch(new Request('https://x/api/license', {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ key: 'vdrv-aaaa-bbbb-cccc', deviceId: 'dev-post-123', deviceName: 'Android 12', platform: 'android', appVersion: '1.9.4' }),
  }), env, {});
  const j = await r.json();
  ok('POST body licence check registers session', r.status === 200 && j.ok === true && !!j.sessionId);
  const r2 = await worker.fetch(new Request('https://x/api/status', {
    method: 'POST',
    headers: { 'content-type': 'application/json', authorization: 'Bearer VDRV-AAAA-BBBB-CCCC' },
    body: JSON.stringify({ deviceId: 'dev-post-123' }),
  }), env, {});
  const j2 = await r2.json();
  ok('Authorization header + POST status', r2.status === 200 && j2.ok === true && j2.sessionActive === true);
  const r3 = await worker.fetch(new Request('https://x/api/license', {
    method: 'POST', headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ deviceId: 'dev-post-123' }),
  }), env, {});
  ok('POST without key -> 400 missing-key', r3.status === 400);
}
console.log(fails ? `${fails} FAILURES` : 'ALL PASS');
process.exit(fails ? 1 : 0);
