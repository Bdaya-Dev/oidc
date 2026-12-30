// The two servers of the test, both on a loopback port of their own: the app
// (with the redirect page under test) and an OpenID provider.
import { createHash, generateKeyPairSync, randomUUID, sign } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { createServer } from 'node:http';

const clientId = 'same-tab-app';
export const subject = 'same-tab-person';

export async function listen(handler) {
  const server = createServer((req, res) => {
    handler(req, res, new URL(req.url, `http://${req.headers.host}`)).catch(
      (error) => {
        res.writeHead(500).end(String(error));
      },
    );
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  return {
    origin: `http://127.0.0.1:${server.address().port}`,
    close: () =>
      new Promise((resolve) => {
        server.close(resolve);
        server.closeAllConnections();
      }),
  };
}

/** Every file of the app is sent with `headers` as well. */
export async function startApp({ redirectPage, issuer, headers = {} }) {
  // Where the two example apps' pages load the script from: a Flutter web
  // build serves it under `assets/`, a `webdev` one without it.
  const script = [
    new URL('../../packages/oidc_web_core/lib/redirect.js', import.meta.url),
    'text/javascript',
  ];
  const files = {
    '/assets/packages/oidc_web_core/redirect.js': script,
    '/packages/oidc_web_core/redirect.js': script,
    '/': [new URL('app/index.html', import.meta.url), 'text/html'],
    '/redirect.html': [redirectPage, 'text/html'],
    '/main.dart.js': [
      new URL('build/main.dart.js', import.meta.url),
      'text/javascript',
    ],
  };
  return listen(async (req, res, url) => {
    if (url.pathname === '/config.json') {
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ issuer }));
      return;
    }
    const file = files[url.pathname];
    if (!file) {
      res.writeHead(404).end();
      return;
    }
    const content = await readFile(file[0]);
    res.writeHead(200, { ...headers, 'content-type': file[1] }).end(content);
  });
}

const base64url = (value) => Buffer.from(value).toString('base64url');

/**
 * Every refresh token works once. One that comes back ends the session it
 * belongs to (RFC 9700, section 4.14.2), unless `toleratesReuse` is set.
 *
 * `openerPolicy` is the Cross-Origin-Opener-Policy of the sign-in page. With
 * `same-origin` the browser separates a tab from the app that has opened it, for
 * good: they run side by side, and the app sees the tab as closed.
 *
 * With `greetsFirst` a page without that header comes before the sign-in page.
 * With `confirmsSignOut` a sign-out has a page too, with a link to go on.
 *
 * A request with `prompt=none` gets its answer without a page.
 *
 * `beforeSignInPage` in the hooks holds the first page back.
 */
export async function startProvider({
  accessTokenSeconds = 3600,
  toleratesReuse = false,
  revocation = false,
  openerPolicy = null,
  greetsFirst = false,
  confirmsSignOut = false,
} = {}) {
  const { publicKey, privateKey } = generateKeyPairSync('rsa', {
    modulusLength: 2048,
  });
  const jwk = {
    ...publicKey.export({ format: 'jwk' }),
    alg: 'RS256',
    use: 'sig',
    kid: 'k1',
  };
  const codes = new Map();
  // The session of each refresh token.
  const sessions = new Map();
  const used = new Set();
  // Who signs in. A test can change it.
  const person = { subject };
  // What the app asked for, so a test can tell a restored session from a new
  // sign-in, and look for the tokens in the browser's storage.
  const seen = {
    authorize: 0,
    token: 0,
    endSession: 0,
    tokens: [],
    refreshes: 0,
    reused: 0,
    revoked: [],
  };
  // What a test does before the provider shows its sign-in page, before it looks
  // at a refresh, and before the app gets the answer to that.
  const hooks = {
    beforeSignInPage: null,
    beforeRefresh: null,
    beforeRefreshAnswer: null,
  };
  let origin;

  const idToken = (sub, nonce) => {
    const now = Math.floor(Date.now() / 1000);
    const signingInput = [
      { alg: 'RS256', kid: 'k1' },
      {
        iss: origin,
        aud: clientId,
        sub,
        iat: now,
        exp: now + 3600,
        nonce,
      },
    ]
      .map((part) => base64url(JSON.stringify(part)))
      .join('.');
    const signature = sign('sha256', Buffer.from(signingInput), privateKey);
    return `${signingInput}.${base64url(signature)}`;
  };

  const issue = (session, nonce) => {
    const tokens = {
      access_token: `access-${randomUUID()}`,
      refresh_token: `refresh-${randomUUID()}`,
      id_token: idToken(session.subject, nonce),
      token_type: 'Bearer',
      expires_in: accessTokenSeconds,
    };
    sessions.set(tokens.refresh_token, session);
    seen.tokens.push(
      tokens.access_token,
      tokens.refresh_token,
      tokens.id_token,
    );
    return tokens;
  };

  const refresh = async (req, res, token) => {
    await hooks.beforeRefresh?.(req);
    // The tab was closed.
    if (req.socket.destroyed) return;
    const session = sessions.get(token);
    let answer = [400, { error: 'invalid_grant' }];
    if (used.has(token)) {
      seen.reused += 1;
      if (!toleratesReuse) session.ended = true;
    } else if (session && !session.ended) {
      used.add(token);
      seen.refreshes += 1;
      answer = [200, issue(session)];
    }
    await hooks.beforeRefreshAnswer?.(req);
    return json(res, ...answer);
  };

  const json = (res, status, body) => {
    res.writeHead(status, {
      'content-type': 'application/json',
      'access-control-allow-origin': '*',
      'cache-control': 'no-store',
    });
    res.end(JSON.stringify(body));
  };
  const redirect = (res, to, parameters) => {
    const url = new URL(to);
    for (const [name, value] of Object.entries(parameters)) {
      if (value !== null) url.searchParams.set(name, value);
    }
    res.writeHead(302, { location: url.href }).end();
  };
  /** A page with a link for each of [links], which keep the query of [url]. */
  const page = (res, url, links, headers = {}) => {
    res.writeHead(200, {
      'content-type': 'text/html',
      'cache-control': 'no-store',
      ...headers,
    });
    const query = url.search.replaceAll('"', '&quot;');
    res.end(
      `<!DOCTYPE html><title>Provider</title>` +
        links
          .map((name) => `<a id="${name}" href="/${name}${query}">${name}</a>`)
          .join(' '),
    );
  };
  /** The sign-in page. It waits for the person, who can also go back. */
  const signInPage = (res, url) =>
    page(
      res,
      url,
      ['approve', 'deny'],
      openerPolicy ? { 'cross-origin-opener-policy': openerPolicy } : {},
    );

  /** Sends the browser back to the app with a code. */
  const approve = (res, query) => {
    const code = randomUUID();
    codes.set(code, {
      redirectUri: query.get('redirect_uri'),
      challenge: query.get('code_challenge'),
      nonce: query.get('nonce'),
      subject: person.subject,
    });
    return redirect(res, query.get('redirect_uri'), {
      code,
      state: query.get('state'),
    });
  };

  // The paths that answer 503, as while the provider is down.
  const down = new Set();
  const server = await listen(async (req, res, url) => {
    const query = url.searchParams;
    if (down.has(url.pathname)) {
      return json(res, 503, { error: 'temporarily_unavailable' });
    }
    switch (url.pathname) {
      case '/.well-known/openid-configuration':
        return json(res, 200, {
          issuer: origin,
          authorization_endpoint: `${origin}/authorize`,
          token_endpoint: `${origin}/token`,
          jwks_uri: `${origin}/jwks`,
          end_session_endpoint: `${origin}/end-session`,
          ...(revocation && { revocation_endpoint: `${origin}/revoke` }),
          response_types_supported: ['code'],
          subject_types_supported: ['public'],
          id_token_signing_alg_values_supported: ['RS256'],
          code_challenge_methods_supported: ['S256'],
          token_endpoint_auth_methods_supported: ['none'],
        });
      case '/jwks':
        return json(res, 200, { keys: [jwk] });
      case '/authorize':
        seen.authorize += 1;
        if (query.get('prompt') === 'none') return approve(res, query);
        await hooks.beforeSignInPage?.();
        return greetsFirst
          ? page(res, url, ['continue'])
          : signInPage(res, url);
      case '/continue':
        return signInPage(res, url);
      case '/approve':
        return approve(res, query);
      case '/deny':
        return redirect(res, query.get('redirect_uri'), {
          error: 'access_denied',
          state: query.get('state'),
        });
      case '/token': {
        seen.token += 1;
        let body = '';
        for await (const chunk of req) body += chunk;
        const form = new URLSearchParams(body);
        if (form.get('grant_type') === 'refresh_token') {
          return refresh(req, res, form.get('refresh_token'));
        }
        const grant = codes.get(form.get('code'));
        codes.delete(form.get('code'));
        const verifier = form.get('code_verifier') ?? '';
        if (
          !grant ||
          form.get('redirect_uri') !== grant.redirectUri ||
          createHash('sha256').update(verifier).digest('base64url') !==
            grant.challenge
        ) {
          return json(res, 400, { error: 'invalid_grant' });
        }
        const session = { ended: false, subject: grant.subject };
        return json(res, 200, issue(session, grant.nonce));
      }
      case '/revoke': {
        let body = '';
        for await (const chunk of req) body += chunk;
        const token = new URLSearchParams(body).get('token');
        seen.revoked.push(token);
        used.add(token);
        return json(res, 200, {});
      }
      case '/end-session':
        seen.endSession += 1;
        if (confirmsSignOut) return page(res, url, ['leave']);
      // falls through
      case '/leave':
        return redirect(res, query.get('post_logout_redirect_uri'), {
          state: query.get('state'),
        });
      default:
        res.writeHead(404).end();
    }
  });
  server.down = down;
  origin = server.origin;
  return { ...server, seen, hooks, person };
}
