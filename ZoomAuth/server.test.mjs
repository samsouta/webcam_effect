import assert from 'node:assert/strict';
import { createHash, createHmac, randomBytes } from 'node:crypto';
import { once } from 'node:events';
import test from 'node:test';
import { createAuthServer, meetingJWT } from './server.mjs';

test('meeting credentials are time-limited and signed for the attendee role', () => {
  const jwt = meetingJWT('example-id', 'example-secret', '123456789', 2_000_000_000);
  const [header, payload, signature] = jwt.split('.');
  assert.equal(signature, createHmac('sha256', 'example-secret').update(header + '.' + payload).digest('base64url'));
  const claims = JSON.parse(Buffer.from(payload, 'base64url'));
  assert.equal(claims.role, 0);
  assert.equal(claims.mn, '123456789');
  assert.equal(claims.exp, 2_000_001_800);
});

test('authentication binds the callback to the iPhone and requires a live session to issue tokens', async () => {
  const fetchZoom = async (url, { headers } = {}) => {
    if (url === 'https://zoom.us/oauth/token') {
      assert.match(headers.Authorization, /^Basic /);
      return Response.json({ access_token: 'test-access', expires_in: 3600 });
    }
    assert.equal(url, 'https://api.zoom.us/v2/users/me/token?type=zak');
    assert.equal(headers.Authorization, 'Bearer test-access');
    return Response.json({ token: 'test-zak' });
  };
  const server = createAuthServer({
    clientId: 'app', secret: 'test-secret', publicURL: 'https://example.test', fetchZoom
  });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  const origin = 'http://127.0.0.1:' + server.address().port;
  const post = (path, data, session) => fetch(origin + path, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', ...(session && { Authorization: 'Bearer ' + session }) },
    body: JSON.stringify(data)
  });
  try {
    assert.equal((await post('/meeting-credentials', { meetingNumber: '123456789' })).status, 401);
    const verifier = randomBytes(32).toString('base64url');
    const challenge = createHash('sha256').update(verifier).digest('base64url');
    const start = await fetch(origin + '/oauth/start?challenge=' + challenge, { redirect: 'manual' });
    assert.equal(start.status, 302);
    const auth = new URL(start.headers.get('location'));
    assert.equal(auth.searchParams.get('redirect_uri'), 'https://example.test/oauth/callback');
    const callback = await fetch(origin + '/oauth/callback?code=zoom-code&state=' +
      auth.searchParams.get('state'), { redirect: 'manual' });
    const code = new URL(callback.headers.get('location')).searchParams.get('code');

    assert.equal((await post('/oauth/exchange', { code, verifier: randomBytes(32).toString('base64url') })).status, 401);
    const exchange = await post('/oauth/exchange', { code, verifier });
    const { session } = await exchange.json();
    assert.equal(exchange.status, 200);
    assert.equal((await post('/oauth/exchange', { code, verifier })).status, 401);
    assert.equal((await post('/meeting-credentials', { meetingNumber: 'bad-id' }, session)).status, 400);
    const credentials = await post('/meeting-credentials', { meetingNumber: '123456789' }, session);
    assert.equal(credentials.status, 200);
    const data = await credentials.json();
    assert.equal(data.zak, 'test-zak');
    assert.match(data.jwt, /^[-\w]+\.[-\w]+\.[-\w]+$/);
    assert.equal((await post('/session/end', {}, session)).status, 200);
    assert.equal((await post('/meeting-credentials', { meetingNumber: '123456789' }, session)).status, 401);
  } finally {
    server.close();
    await once(server, 'close');
  }
});
