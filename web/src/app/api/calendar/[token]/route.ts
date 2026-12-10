import { createClient } from '@supabase/supabase-js';
import { buildCalendar, feedToken, type FeedRow } from '@/lib/ics';
import { isSupabaseConfigured, supabaseAnonKey, supabaseUrl } from '@/lib/supabase/env';

/**
 * The calendar feed (Phase 29, migration 253): `GET /api/calendar/<token>.ics`.
 *
 * A calendar app has no session, so this route is public (proxy-session PUBLIC_PATHS) and reads with the
 * publishable key: `calendar_feed_events` hashes the token and returns only its owner's rows, or none. A
 * token that matches nothing gets the same empty calendar as a student with nothing due, so the answer
 * never says which tokens exist. The token is never logged.
 */
export const dynamic = 'force-dynamic';

export async function GET(_request: Request, ctx: { params: Promise<{ token: string }> }): Promise<Response> {
  const token = feedToken((await ctx.params).token);
  if (!token || !isSupabaseConfigured()) return new Response('Not found', { status: 404 });

  const supabase = createClient(supabaseUrl(), supabaseAnonKey(), {
    auth: { persistSession: false, autoRefreshToken: false },
  });
  // Untyped until database.types.ts is regenerated from a database that has 253.
  const { data, error } = await (supabase.rpc as unknown as (fn: string, args: object) => Promise<{ data: FeedRow[] | null; error: unknown }>)(
    'calendar_feed_events',
    { p_token: token },
  );
  if (error) return new Response('Calendar unavailable', { status: 503 });

  return new Response(buildCalendar(data ?? [], new Date()), {
    status: 200,
    headers: {
      'content-type': 'text/calendar; charset=utf-8',
      'cache-control': 'private, max-age=900',
      'referrer-policy': 'no-referrer',
      'x-robots-tag': 'noindex',
    },
  });
}
