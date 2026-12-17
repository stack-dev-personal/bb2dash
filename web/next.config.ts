import type { NextConfig } from 'next';

const nextConfig: NextConfig = {
  reactStrictMode: true,
  typedRoutes: false,
  // `next dev` only: Next's own round badge sits at the bottom left by default, on top of the assistant
  // bubble (Phase 33), and takes its presses. It moves to the other corner; a build draws no badge.
  devIndicators: { position: 'bottom-right' },
};

export default nextConfig;
