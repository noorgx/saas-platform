// Authentication against Keycloak. The dashboard sends a Keycloak-issued OIDC access token (RS256); it is
// verified against the realm's JWKS, then the subject is mapped to a tenant and role. A dev-token escape
// hatch (DEV_AUTH=1) lets the test suite and local runs act as a user without a running Keycloak.
import { createRemoteJWKSet, jwtVerify } from 'jose';
import type { FastifyReply, FastifyRequest } from 'fastify';
import { pool } from './db.js';

export interface Principal {
  sub: string;
  email: string;
  tenantId: string;
  userId: string;
  role: string;
}

const issuer = process.env.KEYCLOAK_ISSUER ?? '';
const jwks = issuer ? createRemoteJWKSet(new URL(`${issuer}/protocol/openid-connect/certs`)) : null;

async function verifyToken(token: string): Promise<{ sub: string; email: string }> {
  if (process.env.DEV_AUTH === '1' && token.startsWith('dev.')) {
    // Format: dev.<sub>.<email>, only when DEV_AUTH is on (never in production). The sub has no dots; the
    // email does, so split at the first dot after the prefix only.
    const rest = token.slice('dev.'.length);
    const dot = rest.indexOf('.');
    const sub = dot > 0 ? rest.slice(0, dot) : '';
    const email = dot > 0 ? rest.slice(dot + 1) : '';
    if (!sub || !email.includes('@')) throw new Error('bad dev token');
    return { sub, email };
  }
  if (!jwks) throw new Error('KEYCLOAK_ISSUER not set');
  const { payload } = await jwtVerify(token, jwks, { issuer });
  return { sub: String(payload.sub), email: String(payload.email ?? '') };
}

// Resolve the caller to a tenant. A verified user with no tenant yet (just registered) has tenantId ''.
export async function authenticate(req: FastifyRequest): Promise<Principal | { sub: string; email: string }> {
  const h = req.headers.authorization;
  if (!h?.startsWith('Bearer ')) throw new Error('missing token');
  const { sub, email } = await verifyToken(h.slice(7));
  const r = await pool.query('SELECT tenant_id, user_id, role, email FROM resolve_user($1)', [sub]);
  if (r.rowCount === 0) return { sub, email };
  const row = r.rows[0];
  return { sub, email: row.email, tenantId: row.tenant_id, userId: row.user_id, role: row.role };
}

export function requireTenant(p: Principal | { sub: string; email: string }): asserts p is Principal {
  if (!('tenantId' in p)) throw new Error('no tenant for this user; sign up first');
}

// Fastify preHandler that attaches the principal, or 401s.
export async function authGuard(req: FastifyRequest, reply: FastifyReply): Promise<void> {
  try {
    (req as FastifyRequest & { principal: Principal | { sub: string; email: string } }).principal = await authenticate(req);
  } catch (e) {
    reply.code(401).send({ error: (e as Error).message });
  }
}
