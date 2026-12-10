import { afterEach, describe, expect, it } from 'vitest';
import { checkSignup, normaliseInvite, signupEnabled, signupErrorText } from '@/lib/signup';

describe('sign-up by invite (Phase 29 on 240)', () => {
  afterEach(() => {
    delete process.env.NEXT_PUBLIC_SIGNUP_ENABLED;
  });

  it('is off unless the deployment turns it on', () => {
    expect(signupEnabled()).toBe(false);
    process.env.NEXT_PUBLIC_SIGNUP_ENABLED = '1';
    expect(signupEnabled()).toBe(true);
  });

  it('checks the domain, a long enough password and the invite shape before asking the server', () => {
    expect(checkSignup('a@syr.edu', 'ten chars!', 'ABCD1234')).toBeNull();
    expect(checkSignup('A@SYR.EDU ', 'ten chars!', ' abcd1234 ')).toBeNull();
    expect(checkSignup('a@gmail.com', 'ten chars!', 'ABCD1234')).toBe('email');
    expect(checkSignup('a@syr.edu.evil.com', 'ten chars!', 'ABCD1234')).toBe('email');
    expect(checkSignup('a@syr.edu', 'short', 'ABCD1234')).toBe('password');
    expect(checkSignup('a@syr.edu', 'ten chars!', 'abc')).toBe('invite');
    expect(normaliseInvite(' abcd1234 ')).toBe('ABCD1234');
  });

  it('turns the gate\'s refusal into words and passes anything else through', () => {
    expect(signupErrorText('Database error saving new user')).toMatch(/@syr\.edu.*invite code/);
    expect(signupErrorText('Email rate limit exceeded')).toBe('Email rate limit exceeded');
  });
});
