import type { Metadata } from 'next';
import './globals.css';
export const metadata: Metadata = { title: { default: 'MotorNexa | Staff portal', template: '%s | MotorNexa' }, description: 'MotorNexa dealership workspace', robots: { index: false, follow: false } };
export default function RootLayout({ children }: { children: React.ReactNode }) { return <html lang="en"><body>{children}</body></html>; }
