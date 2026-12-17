import type { NextConfig } from 'next';
// The control-plane base URL is read at request time from the server environment.
const config: NextConfig = { output: 'standalone' };
export default config;
