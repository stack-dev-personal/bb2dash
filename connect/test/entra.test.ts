import { describe, expect, it } from 'vitest';

import { classify, hostOf, type Snapshot } from '../src/entra.js';

const hosts = { blackboardOrigin: 'https://blackboard.syracuse.edu', loginHosts: ['login.microsoftonline.com'] };
const ms = (visible: Snapshot['visible'], text: Snapshot['text'] = {}): Snapshot => ({
  url: 'https://login.microsoftonline.com/common/login',
  visible,
  text,
});

describe('classify', () => {
  it('Blackboard is signed in; any other site is unknown', () => {
    expect(classify({ url: 'https://blackboard.syracuse.edu/ultra/', visible: {}, text: {} }, hosts)).toEqual({ kind: 'signed_in' });
    expect(classify({ url: 'https://evil.example/login', visible: { password: true }, text: {} }, hosts)).toEqual({
      kind: 'unknown',
      host: 'evil.example',
    });
    expect(classify({ url: 'not a url', visible: {}, text: {} }, hosts)).toEqual({ kind: 'unknown', host: null });
  });

  it('reads each Entra step', () => {
    expect(classify(ms({ email: true }), hosts)).toEqual({ kind: 'email' });
    expect(classify(ms({ email: true, usernameError: true }), hosts)).toEqual({ kind: 'bad_username' });
    expect(classify(ms({ password: true }), hosts)).toEqual({ kind: 'password' });
    expect(classify(ms({ password: true, passwordError: true }), hosts)).toEqual({ kind: 'bad_password' });
    expect(classify(ms({ numberMatch: true }, { numberMatch: ' 42 ' }), hosts)).toEqual({ kind: 'number_match', number: '42' });
    expect(classify(ms({ pushApprove: true }), hosts)).toEqual({ kind: 'push_approve' });
    expect(classify(ms({ code: true }), hosts)).toEqual({ kind: 'code_entry', error: false });
    expect(classify(ms({ code: true, codeError: true }), hosts)).toEqual({ kind: 'code_entry', error: true });
    expect(classify(ms({ kmsi: true, submit: true }), hosts)).toEqual({ kind: 'kmsi' });
    expect(classify(ms({ mfaDenied: true, pushApprove: true }), hosts)).toEqual({ kind: 'mfa_denied' });
    expect(classify(ms({ mfaTimedOut: true }), hosts)).toEqual({ kind: 'mfa_timed_out' });
  });

  it('never acts on an account picker, a service error, or a number it cannot read', () => {
    const unknown = { kind: 'unknown', host: 'login.microsoftonline.com' };
    expect(classify(ms({ accountTile: true, email: true }), hosts)).toEqual(unknown);
    expect(classify(ms({ serviceException: true }), hosts)).toEqual(unknown);
    expect(classify(ms({ numberMatch: true }, { numberMatch: 'Enter 42 now' }), hosts)).toEqual(unknown);
    expect(classify(ms({}), hosts)).toEqual(unknown);
  });

  it('hostOf keeps the port and lowercases', () => {
    expect(hostOf('http://LocalHost:8080/x')).toBe('localhost:8080');
    expect(hostOf(null)).toBeNull();
  });
});
