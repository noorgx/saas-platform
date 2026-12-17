// Auth.js (NextAuth v5) with the Keycloak OIDC provider. The Keycloak access token is kept in the session
// so the dashboard's server routes can call the control plane as the signed-in user. A dev-login path
// (DEV_AUTH=1) mints a `dev.<sub>.<email>` token locally, so the dashboard can be run and shown without a
// Keycloak round trip; it is never enabled in production.
import NextAuth from 'next-auth';
import Keycloak from 'next-auth/providers/keycloak';
import Credentials from 'next-auth/providers/credentials';

const providers = [] as never[];
if (process.env.KEYCLOAK_ISSUER) {
  providers.push(Keycloak({ issuer: process.env.KEYCLOAK_ISSUER, clientId: process.env.KEYCLOAK_CLIENT_ID!, clientSecret: process.env.KEYCLOAK_CLIENT_SECRET! }) as never);
}
if (process.env.DEV_AUTH === '1') {
  providers.push(
    Credentials({
      name: 'Dev login',
      credentials: { email: { label: 'Email' } },
      authorize: (c) => {
        const email = String(c?.email ?? 'demo@acme.test');
        const sub = 'dev-' + email.toLowerCase().replace(/[^a-z0-9]/g, '-'); // no dots: the token splits on the first one
        return { id: sub, email, name: email, accessToken: `dev.${sub}.${email}` } as never;
      },
    }) as never,
  );
}

export const { handlers, auth, signIn, signOut } = NextAuth({
  providers,
  callbacks: {
    jwt({ token, account, user }) {
      if (account?.access_token) token.accessToken = account.access_token;
      if ((user as { accessToken?: string })?.accessToken) token.accessToken = (user as { accessToken?: string }).accessToken;
      return token;
    },
    session({ session, token }) {
      (session as { accessToken?: string }).accessToken = token.accessToken as string;
      return session;
    },
  },
});
