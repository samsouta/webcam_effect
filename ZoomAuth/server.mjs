import { createHash, createHmac, randomBytes, timingSafeEqual } from 'node:crypto';
import { createServer } from 'node:http';
import { pathToFileURL } from 'node:url';

const token = () => randomBytes(32).toString('base64url');
const digest = value => createHash('sha256').update(value).digest('base64url');
const validToken = value => typeof value === 'string' && /^[A-Za-z0-9_-]{43}$/.test(value);
const same = (first, second) => first.length === second.length &&
  timingSafeEqual(Buffer.from(first), Buffer.from(second));

class HttpError extends Error {
  constructor(status, message) {
    super(message);
    this.status = status;
  }
}

export function meetingJWT(clientId, secret, meetingNumber, now = Math.floor(Date.now() / 1000)) {
  const header = Buffer.from(JSON.stringify({ alg: 'HS256', typ: 'JWT' })).toString('base64url');
  const claims = Buffer.from(JSON.stringify({
    appKey: clientId, sdkKey: clientId, mn: meetingNumber, role: 0,
    iat: now - 30, exp: now + 1800, tokenExp: now + 1800
  })).toString('base64url');
  const message = header + '.' + claims;
  return message + '.' + createHmac('sha256', secret).update(message).digest('base64url');
}

async function body(request) {
  if (!/^application\/json(?:;|$)/i.test(request.headers['content-type'] ?? '')) {
    throw new HttpError(415, 'Send a JSON request.');
  }
  const parts = [];
  let length = 0;
  for await (const part of request) {
    length += part.length;
    if (length > 8192) throw new HttpError(413, 'Request too large.');
    parts.push(part);
  }
  try {
    const data = JSON.parse(Buffer.concat(parts).toString('utf8'));
    if (data && typeof data === 'object' && !Array.isArray(data)) return data;
  } catch {}
  throw new HttpError(400, 'Invalid JSON request.');
}

export function createAuthServer({ clientId, secret, publicURL, fetchZoom = fetch }) {
  const base = new URL(publicURL);
  if (base.protocol !== 'https:' || base.pathname !== '/' || base.search || base.hash ||
      base.username || base.password || !clientId || !secret) {
    throw new Error('Configure the Zoom client ID, secret, and a public HTTPS origin.');
  }
  const redirectURI = new URL('/oauth/callback', base).href;
  const pending = new Map();
  const exchanges = new Map();
  const sessions = new Map();

  async function handler(req, res) {
    res.setHeader('Cache-Control', 'no-store');
    res.setHeader('Referrer-Policy', 'no-referrer');
    res.setHeader('X-Content-Type-Options', 'nosniff');

    const url = new URL(req.url, base);
    const now = Date.now();
    for (const map of [pending, exchanges, sessions]) {
      for (const [key, value] of map) if (value.expires <= now) map.delete(key);
    }

    function send(status, data) {
      res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8' });
      res.end(JSON.stringify(data));
    }
    function redirect(location) {
      res.writeHead(302, { Location: location });
      res.end();
    }

    if (req.method === 'GET' && url.pathname === '/health') {
      return send(200, { status: 'ok' });
    }

    if (req.method === 'GET' && url.pathname === '/oauth/start') {
      const challenge = url.searchParams.get('challenge');
      if (!validToken(challenge)) throw new HttpError(400, 'A sign-in challenge is required.');
      if (pending.size >= 256) throw new HttpError(503, 'Try signing in again shortly.');
      const state = token();
      pending.set(state, { challenge, expires: now + 10 * 60 * 1000 });
      const authorization = new URL('https://zoom.us/oauth/authorize');
      authorization.search = new URLSearchParams({
        response_type: 'code', client_id: clientId, redirect_uri: redirectURI, state
      });
      return redirect(authorization.href);
    }

    if (req.method === 'GET' && url.pathname === '/oauth/callback') {
      const state = url.searchParams.get('state');
      const authorization = pending.get(state);
      pending.delete(state);
      if (!authorization) throw new HttpError(400, 'This sign-in link expired. Restart from Chaw Camera.');
      const callback = new URL('chawcamera://zoom-auth');
      const code = url.searchParams.get('code');
      if (!code || url.searchParams.has('error')) {
        callback.searchParams.set('error', 'Sign-in was canceled.');
        return redirect(callback.href);
      }
      if (exchanges.size >= 256) throw new HttpError(503, 'Try signing in again shortly.');
      let credentials;
      try {
        const response = await fetchZoom('https://zoom.us/oauth/token', {
          method: 'POST',
          redirect: 'error',
          headers: { Authorization: 'Basic ' + Buffer.from(clientId + ':' + secret).toString('base64') },
          body: new URLSearchParams({ grant_type: 'authorization_code', code, redirect_uri: redirectURI }),
          signal: AbortSignal.timeout(10000)
        });
        if (response.ok) credentials = await response.json();
      } catch {}
      if (typeof credentials?.access_token !== 'string' || !(credentials.expires_in > 0)) {
        callback.searchParams.set('error', 'Zoom could not authorize the account. Try again.');
        return redirect(callback.href);
      }
      const exchange = token();
      exchanges.set(exchange, {
        challenge: authorization.challenge, access: credentials.access_token,
        expires: Date.now() + 60 * 1000,
        accessExpiry: Date.now() + Math.min(credentials.expires_in, 3600) * 1000
      });
      callback.searchParams.set('code', exchange);
      return redirect(callback.href);
    }

    if (req.method === 'POST' && url.pathname === '/oauth/exchange') {
      const { code, verifier } = await body(req);
      const exchange = exchanges.get(code);
      if (!exchange || !validToken(verifier) || !same(exchange.challenge, digest(verifier))) {
        throw new HttpError(401, 'This sign-in could not be verified. Restart from Chaw Camera.');
      }
      if (sessions.size >= 256) throw new HttpError(503, 'Try signing in again shortly.');
      exchanges.delete(code);
      const session = token();
      sessions.set(digest(session), { access: exchange.access, expires: exchange.accessExpiry });
      return send(200, { session });
    }

    if (req.method === 'POST' && ['/meeting-credentials', '/session/end'].includes(url.pathname)) {
      const bearer = /^Bearer ([A-Za-z0-9_-]{43})$/.exec(req.headers.authorization ?? '')?.[1];
      const key = bearer && digest(bearer);
      const session = key && sessions.get(key);
      if (!session) throw new HttpError(401, 'Sign in to Zoom again.');
      if (url.pathname === '/session/end') {
        sessions.delete(key);
        return send(200, { status: 'ok' });
      }
      const { meetingNumber } = await body(req);
      if (typeof meetingNumber !== 'string' || !/^\d{9,11}$/.test(meetingNumber)) {
        throw new HttpError(400, 'Enter a valid Zoom meeting number.');
      }
      const response = await fetchZoom('https://api.zoom.us/v2/users/me/token?type=zak', {
        redirect: 'error',
        headers: { Authorization: 'Bearer ' + session.access },
        signal: AbortSignal.timeout(10000)
      });
      if (response.status === 401) {
        sessions.delete(key);
        throw new HttpError(401, 'Sign in to Zoom again.');
      }
      if (!response.ok) throw new HttpError(502, 'Zoom could not issue a meeting token. Check the app scopes.');
      const { token: zak } = await response.json();
      if (!zak || typeof zak !== 'string') throw new HttpError(502, 'Zoom returned an empty meeting token.');
      return send(200, { jwt: meetingJWT(clientId, secret, meetingNumber), zak });
    }

    throw new HttpError(404, 'Unknown endpoint.');
  }

  return createServer((req, res) => {
    handler(req, res).catch(error => {
      if (res.headersSent) return res.end();
      res.writeHead(error instanceof HttpError ? error.status : 502,
                    { 'Content-Type': 'application/json; charset=utf-8' });
      res.end(JSON.stringify({ error: error instanceof HttpError ? error.message : 'Zoom sign-in is temporarily unavailable.' }));
    });
  });
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const { ZOOM_CLIENT_ID, ZOOM_CLIENT_SECRET, CHAW_AUTH_ORIGIN, PORT } = process.env;
  const server = createAuthServer({ clientId: ZOOM_CLIENT_ID, secret: ZOOM_CLIENT_SECRET, publicURL: CHAW_AUTH_ORIGIN });
  server.listen(Number(PORT ?? 8787), '127.0.0.1', () => {
    console.log('Chaw Zoom authentication server is listening on loopback.');
  });
}
