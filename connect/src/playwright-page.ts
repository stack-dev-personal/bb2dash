/**
 * The Playwright side of `SignInPage`, and the tenant's browser profile.
 *
 * One persistent profile directory per tenant: the cookies that keep a student signed in live there and
 * nowhere else, and `wipeProfile` deletes the directory when the student disconnects. Chromium's password
 * manager and form autofill are turned off in the profile's Preferences before every launch, so the
 * browser never keeps its own copy of what the driver types (the canary test checks the files).
 * Tracing, video and screenshots are never started here.
 */

import fs from 'node:fs/promises';
import path from 'node:path';

import type { BrowserContext, Page } from 'playwright';

import { SELECTORS, type SelectorName, type Snapshot } from './entra.js';
import type { SignInPage } from './driver.js';
import type { CrawlPage } from './ingest.js';

const FIELD_SELECTOR = { email: SELECTORS.email, password: SELECTORS.password, code: SELECTORS.code } as const;
const ACTION_TIMEOUT_MS = 10_000;
const SETTLE_TIMEOUT_MS = 10_000;

/** Preferences that keep Chromium from saving typed passwords or form entries. */
export const QUIET_PREFERENCES = Object.freeze({
  credentials_enable_service: false,
  credentials_enable_autosignin: false,
  profile: { password_manager_enabled: false },
  autofill: { enabled: false, profile_enabled: false, credit_card_enabled: false },
});

/** Merges QUIET_PREFERENCES into `<profile>/Default/Preferences`, creating it on first use. */
export async function quietProfile(profileDir: string): Promise<void> {
  const file = path.join(profileDir, 'Default', 'Preferences');
  await fs.mkdir(path.dirname(file), { recursive: true, mode: 0o700 });
  let current: Record<string, unknown> = {};
  try {
    current = JSON.parse(await fs.readFile(file, 'utf8')) as Record<string, unknown>;
  } catch {
    current = {};
  }
  const merged = deepMerge(current, QUIET_PREFERENCES as unknown as Record<string, unknown>);
  await fs.writeFile(file, JSON.stringify(merged), { mode: 0o600 });
}

function deepMerge(base: Record<string, unknown>, over: Record<string, unknown>): Record<string, unknown> {
  const out: Record<string, unknown> = { ...base };
  for (const [k, v] of Object.entries(over)) {
    const b = out[k];
    out[k] =
      v && typeof v === 'object' && !Array.isArray(v) && b && typeof b === 'object' && !Array.isArray(b)
        ? deepMerge(b as Record<string, unknown>, v as Record<string, unknown>)
        : v;
  }
  return out;
}

/** The tenant's profile directory under `root`: the owner id is a uuid, so the name is safe as a path. */
export function profileDirFor(root: string, ownerId: string): string {
  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(ownerId)) {
    throw new Error('owner id is not a uuid');
  }
  return path.join(root, ownerId);
}

/** Deletes a tenant's profile (their Blackboard and Microsoft cookies). */
export async function wipeProfile(root: string, ownerId: string): Promise<void> {
  await fs.rm(profileDirFor(root, ownerId), { recursive: true, force: true });
}

export function playwrightSignInPage(context: BrowserContext, page: Page, probeUrl: string): SignInPage {
  return {
    async goto(url) {
      await page.goto(url, { waitUntil: 'domcontentloaded', timeout: SETTLE_TIMEOUT_MS * 3 });
    },
    async snapshot(): Promise<Snapshot> {
      const visible: Snapshot['visible'] = {};
      const text: Snapshot['text'] = {};
      for (const name of Object.keys(SELECTORS) as SelectorName[]) {
        const loc = page.locator(SELECTORS[name]).first();
        visible[name] = await loc.isVisible().catch(() => false);
      }
      if (visible.numberMatch) {
        text.numberMatch = await page.locator(SELECTORS.numberMatch).first().textContent().catch(() => null);
      }
      return { url: page.url(), visible, text };
    },
    async fill(field, value) {
      await page.locator(FIELD_SELECTOR[field]).first().fill(value, { timeout: ACTION_TIMEOUT_MS });
    },
    async submit() {
      await page.locator(SELECTORS.submit).first().click({ timeout: ACTION_TIMEOUT_MS });
      await page.waitForLoadState('domcontentloaded', { timeout: SETTLE_TIMEOUT_MS }).catch(() => undefined);
    },
    async probe() {
      try {
        const res = await context.request.get(probeUrl, { maxRedirects: 0, timeout: SETTLE_TIMEOUT_MS });
        const status = res.status();
        if (status === 200) return 'alive';
        if (status === 401 || status === 403 || (status >= 300 && status < 400)) return 'dead';
        return 'error';
      } catch {
        return 'error';
      }
    },
  };
}

/** The Playwright side of the crawl step's `CrawlPage` (ingest.ts), on the tenant's own page. */
export function playwrightCrawlPage(page: Page): CrawlPage {
  return {
    currentUrl: () => page.url(),
    async goto(url) {
      await page.goto(url, { waitUntil: 'domcontentloaded', timeout: SETTLE_TIMEOUT_MS * 3 });
    },
    async addScriptTag(scriptPath) {
      await page.addScriptTag({ path: scriptPath }).catch(() => undefined);
    },
    evaluate: (fn, arg) => page.evaluate(fn as never, arg) as never,
    async evaluateScript(source) {
      await page.evaluate(source);
    },
  };
}
