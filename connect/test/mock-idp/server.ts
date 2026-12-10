/**
 * A stand-in for Blackboard and Microsoft's sign-in, for tests only. No real account is ever used.
 *
 * Two hosts on one port, so cookies behave as they do across the real two sites:
 *   http://127.0.0.1:<port>   "Blackboard": /ultra/, /learn/api/public/v1/users/me, /sso/complete
 *   http://localhost:<port>   "Microsoft":  /idp/login → email → password → MFA → "Stay signed in?"
 * The pages carry the element ids the driver reads (entra.ts SELECTORS). The MFA mode is set per test:
 * a number to match (the test approves or denies through /control), a plain push, a six-digit code, or a
 * page the driver must not recognise.
 */

import http from 'node:http';
import type { AddressInfo } from 'node:net';
import { randomBytes } from 'node:crypto';

export type MfaMode = 'number' | 'push' | 'code' | 'unknown';

export interface MockOptions {
  netid: string;
  password: string;
  mfa: MfaMode;
  /** The code the "authenticator" shows, for mode 'code'. */
  code?: string;
  number?: string;
}

export interface MockIdp {
  bbOrigin: string;
  idpHost: string;
  probeUrl: string;
  /** What the "Microsoft" side received, so a test can see the password got there (and only there). */
  received: { path: string; body: Record<string, string> }[];
  approve(): void;
  deny(): void;
  close(): Promise<void>;
}

const page = (title: string, body: string, refresh = false): string =>
  `<!doctype html><html><head><title>${title}</title>${
    refresh ? '<meta http-equiv="refresh" content="1">' : ''
  }</head><body><form method="post">${body}</form></body></html>`;

const submit = (label: string): string => `<input type="submit" id="idSIButton9" value="${label}">`;

export async function startMockIdp(opts: MockOptions): Promise<MockIdp> {
  const sessions = new Set<string>();
  const tickets = new Set<string>();
  const received: MockIdp['received'] = [];
  let mfa: 'pending' | 'approved' | 'denied' = 'pending';
  let port = 0;
  const bb = (): string => `http://127.0.0.1:${port}`;
  const idp = (): string => `http://localhost:${port}`;

  const server = http.createServer((req, res) => {
    const url = new URL(req.url ?? '/', `http://${req.headers.host}`);
    const isBb = (req.headers.host ?? '').startsWith('127.0.0.1');
    const cookie = /bbsess=([a-f0-9]+)/.exec(req.headers.cookie ?? '')?.[1];
    const signedIn = cookie !== undefined && sessions.has(cookie);
    const send = (status: number, html: string, headers: Record<string, string> = {}): void => {
      res.writeHead(status, { 'content-type': 'text/html', ...headers });
      res.end(html);
    };
    const redirect = (to: string, headers: Record<string, string> = {}): void => {
      res.writeHead(302, { location: to, ...headers });
      res.end();
    };

    let raw = '';
    req.on('data', (c: Buffer) => (raw += c.toString('utf8')));
    req.on('end', () => {
      const body = Object.fromEntries(new URLSearchParams(raw));
      if (req.method === 'POST') received.push({ path: url.pathname, body });

      if (isBb) {
        if (url.pathname === '/learn/api/public/v1/users/me') {
          return signedIn ? send(200, '{"id":"_1_1"}', { 'content-type': 'application/json' }) : send(401, '');
        }
        if (url.pathname === '/sso/complete') {
          const t = url.searchParams.get('ticket') ?? '';
          if (!tickets.delete(t)) return send(400, 'bad ticket');
          const s = randomBytes(16).toString('hex');
          sessions.add(s);
          return redirect('/ultra/', { 'set-cookie': `bbsess=${s}; Path=/; HttpOnly; Max-Age=86400` });
        }
        if (url.pathname.startsWith('/ultra')) {
          return signedIn ? send(200, '<h1>Blackboard Ultra</h1>') : redirect(`${idp()}/idp/login`);
        }
        return send(404, '');
      }

      const emailPage = (error: boolean): string =>
        page(
          'Sign in',
          `<input name="loginfmt" type="email">${error ? '<div id="usernameError">Not found</div>' : ''}${submit('Next')}`,
        );
      const passwordPage = (error: boolean): string =>
        page(
          'Enter password',
          `<input name="passwd" type="password">${error ? '<div id="passwordError">Wrong</div>' : ''}${submit('Sign in')}`,
        );
      const kmsiPage = page('Stay signed in?', `<div id="KmsiDescription">Stay signed in?</div>${submit('Yes')}`);
      const mfaPage = (): string => {
        if (mfa === 'approved') return kmsiPage;
        if (mfa === 'denied') return page('Denied', '<div id="idDiv_SAASDS_Description">Request denied</div>');
        if (opts.mfa === 'number') {
          return page('Approve', `<div id="idRichContext_DisplaySign">${opts.number ?? '42'}</div>`, true);
        }
        return page('Approve', '<div id="idDiv_SAOTCAS_Description">Approve on your phone</div>', true);
      };
      const codePage = (error: boolean): string =>
        page(
          'Enter code',
          `<input name="otc" type="tel">${error ? '<span id="idSpan_SAOTCC_Error_OTC">Wrong code</span>' : ''}${submit('Verify')}`,
        );

      switch (url.pathname) {
        case '/idp/login':
          if (req.method === 'GET') return send(200, emailPage(false));
          break;
        case '/idp/wait':
          if (req.method === 'GET') return send(200, mfaPage());
          break;
        case '/control/approve':
          mfa = 'approved';
          return send(200, 'ok');
        case '/control/deny':
          mfa = 'denied';
          return send(200, 'ok');
      }
      if (req.method !== 'POST') return send(404, '');
      // Each form posts to its own page; the step is chosen from which field arrived.
      if ('loginfmt' in body) {
        const ok = body.loginfmt === `${opts.netid}@syr.edu`;
        return send(200, ok ? passwordPage(false) : emailPage(true));
      }
      if ('passwd' in body) {
        if (body.passwd !== opts.password) return send(200, passwordPage(true));
        if (opts.mfa === 'code') return send(200, codePage(false));
        if (opts.mfa === 'unknown') return send(200, page('Something new', '<div id="brandNewThing">?</div>'));
        return redirect('/idp/wait');
      }
      if ('otc' in body) {
        return send(200, body.otc === (opts.code ?? '123456') ? kmsiPage : codePage(true));
      }
      // The KMSI "Yes".
      const t = randomBytes(16).toString('hex');
      tickets.add(t);
      return redirect(`${bb()}/sso/complete?ticket=${t}`);
    });
  });

  await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve));
  port = (server.address() as AddressInfo).port;
  // localhost must reach the same listener: bind is 127.0.0.1, and localhost resolves there in the test box.
  return {
    bbOrigin: bb(),
    idpHost: `localhost:${port}`,
    probeUrl: `${bb()}/learn/api/public/v1/users/me`,
    received,
    approve: () => {
      mfa = 'approved';
    },
    deny: () => {
      mfa = 'denied';
    },
    close: () => new Promise<void>((resolve) => server.close(() => resolve())),
  };
}
