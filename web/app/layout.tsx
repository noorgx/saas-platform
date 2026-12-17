import type { Metadata } from 'next';
import './globals.css';

export const metadata: Metadata = { title: 'SaaS platform', description: 'Multi-tenant SaaS dashboard' };

export default function RootLayout({ children }: { children: React.ReactNode }) {
  return <html lang="en"><body>{children}</body></html>;
}
