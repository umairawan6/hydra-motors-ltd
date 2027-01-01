import type { NextConfig } from 'next';

const isDev = process.env.NODE_ENV === 'development';
const supabaseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL;
const supabaseOrigin = (() => {
  if (!supabaseUrl) return '';
  try { return new URL(supabaseUrl).origin; } catch { return ''; }
})();
const supabaseWs = supabaseOrigin.replace(/^http/, 'ws');
const connectSrc = ["'self'", 'https://*.supabase.co', 'wss://*.supabase.co', 'http://127.0.0.1:*', 'http://localhost:*', 'ws://127.0.0.1:*', 'ws://localhost:*', supabaseOrigin, supabaseWs]
  .filter(Boolean)
  .join(' ');
const imgSrc = ["'self'", 'data:', 'blob:', 'https://*.supabase.co', 'http://127.0.0.1:*', 'http://localhost:*', supabaseOrigin]
  .filter(Boolean)
  .join(' ');
const csp = [
  "default-src 'self'",
  `script-src 'self' 'unsafe-inline'${isDev ? " 'unsafe-eval'" : ''}`,
  "style-src 'self' 'unsafe-inline'",
  `img-src ${imgSrc}`,
  "font-src 'self'",
  `connect-src ${connectSrc}`,
  "object-src 'none'",
  "base-uri 'self'",
  "form-action 'self'",
  "frame-ancestors 'none'",
  ...(isDev ? [] : ['upgrade-insecure-requests']),
].join('; ');

const config: NextConfig = {
  poweredByHeader: false,
  outputFileTracingIncludes: { '/dashboard/invoices/*/pdf': ['./public/branding/hydra-logo.png'] },
  experimental: { serverActions: { bodySizeLimit: '6mb' } },
  async headers() {
    return [{
      source: '/:path*',
      headers: [
        { key: 'X-Content-Type-Options', value: 'nosniff' },
        { key: 'Referrer-Policy', value: 'no-referrer' },
        { key: 'X-Frame-Options', value: 'DENY' },
        { key: 'Content-Security-Policy', value: csp },
        { key: 'Strict-Transport-Security', value: 'max-age=63072000; includeSubDomains' },
        { key: 'Permissions-Policy', value: 'camera=(self), microphone=(), geolocation=()' },
      ],
    }];
  },
};
export default config;
