import type { Metadata } from 'next';
import AiSettingsScreen from '@/components/settings/AiSettings';

export const metadata: Metadata = {
  title: 'AI provider · bb2dash',
};

/**
 * AI provider settings (Phase 30): how the Workspace assistant is paid for,
 * the user's own Anthropic key, and this month's usage. Client-side for the
 * whole screen; the (app) layout supplies the top bar and the sign-in check.
 */
export default function AiSettingsPage() {
  return <AiSettingsScreen />;
}
