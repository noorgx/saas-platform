// Control plane: tenant signup, API keys, usage and audit read models, and billing. Tenant-facing data
// access is RLS-scoped (withTenant); the plane authenticates users through Keycloak.
import Fastify from 'fastify';
import type Stripe from 'stripe';
import { z } from 'zod';
import { pool, withTenant, emit } from './db.js';
import { authenticate, requireTenant, type Principal } from './auth.js';
import { mintKey } from './keys.js';
import { ensureCustomer, startSubscription, reportUsage, stripeEnabled, stripe } from './billing.js';

const app = Fastify({ logger: true });

type Caller = Principal | { sub: string; email: string };
async function caller(req: { headers: Record<string, unknown> }): Promise<Caller> {
  return authenticate(req as never);
}

app.get('/health', async () => ({ status: 'ok', billing: stripeEnabled() }));

// Sign up: provision a tenant for a verified-but-tenantless user, make them owner, mint the first API key.
app.post('/v1/signup', async (req, reply) => {
  let c: Caller;
  try { c = await caller(req); } catch (e) { return reply.code(401).send({ error: (e as Error).message }); }
  if ('tenantId' in c) return reply.code(409).send({ error: 'user already belongs to a tenant' });
  const body = z.object({ name: z.string().min(1), slug: z.string().regex(/^[a-z][a-z0-9-]{1,38}[a-z0-9]$/), plan: z.enum(['free', 'pro', 'scale']).default('free') }).parse(req.body);

  const prov = await pool.query('SELECT provision_tenant($1, $2, $3) AS id', [body.slug, body.name, body.plan]);
  const tenantId = prov.rows[0].id as string;
  const key = mintKey();
  const result = await withTenant(tenantId, async (tx) => {
    const u = await tx.query(
      `INSERT INTO app_user (tenant_id, email, keycloak_sub, role) VALUES ($1, $2, $3, 'owner') RETURNING id`,
      [tenantId, c.email, c.sub],
    );
    await tx.query(`INSERT INTO api_key (tenant_id, prefix, hash, name) VALUES ($1, $2, $3, 'default')`, [tenantId, key.prefix, key.hash]);
    await emit(tx, tenantId, 'tenant.created', { actor: c.email, target: body.slug, plan: body.plan });
    await emit(tx, tenantId, 'apikey.created', { actor: c.email, target: key.prefix });
    return { userId: u.rows[0].id };
  });
  return reply.code(201).send({ tenantId, userId: result.userId, apiKey: key.plaintext, note: 'store the apiKey now; it is not shown again' });
});

// Everything below needs a tenant.
async function tenant(req: { headers: Record<string, unknown> }, reply: { code: (n: number) => { send: (b: unknown) => unknown } }): Promise<Principal | null> {
  let c: Caller;
  try { c = await caller(req); } catch (e) { reply.code(401).send({ error: (e as Error).message }); return null; }
  try { requireTenant(c); return c; } catch (e) { reply.code(403).send({ error: (e as Error).message }); return null; }
}

app.get('/v1/me', async (req, reply) => {
  const p = await tenant(req, reply); if (!p) return;
  return withTenant(p.tenantId, async (tx) => {
    const t = await tx.query('SELECT id, slug, name, plan_id, status FROM tenant');
    return { user: { email: p.email, role: p.role }, tenant: t.rows[0] };
  });
});

app.get('/v1/keys', async (req, reply) => {
  const p = await tenant(req, reply); if (!p) return;
  return withTenant(p.tenantId, async (tx) => {
    const r = await tx.query('SELECT prefix, name, created_at, last_used_at, revoked_at FROM api_key ORDER BY created_at DESC');
    return r.rows;
  });
});

app.post('/v1/keys', async (req, reply) => {
  const p = await tenant(req, reply); if (!p) return;
  const body = z.object({ name: z.string().min(1).default('key') }).parse(req.body ?? {});
  const key = mintKey();
  await withTenant(p.tenantId, async (tx) => {
    await tx.query(`INSERT INTO api_key (tenant_id, prefix, hash, name) VALUES ($1, $2, $3, $4)`, [p.tenantId, key.prefix, key.hash, body.name]);
    await emit(tx, p.tenantId, 'apikey.created', { actor: p.email, target: key.prefix });
  });
  return reply.code(201).send({ apiKey: key.plaintext, prefix: key.prefix });
});

app.delete('/v1/keys/:prefix', async (req, reply) => {
  const p = await tenant(req, reply); if (!p) return;
  const prefix = (req.params as { prefix: string }).prefix;
  const done = await withTenant(p.tenantId, async (tx) => {
    const r = await tx.query('UPDATE api_key SET revoked_at = now() WHERE prefix = $1 AND revoked_at IS NULL', [prefix]);
    if (r.rowCount) await emit(tx, p.tenantId, 'apikey.revoked', { actor: p.email, target: prefix });
    return r.rowCount;
  });
  return done ? reply.send({ revoked: prefix }) : reply.code(404).send({ error: 'key not found' });
});

app.get('/v1/usage', async (req, reply) => {
  const p = await tenant(req, reply); if (!p) return;
  return withTenant(p.tenantId, async (tx) => {
    const usage = await tx.query('SELECT period, count FROM usage_counter ORDER BY period DESC LIMIT 12');
    const quota = await tx.query('SELECT period, used, quota_limit FROM quota_state');
    return { usage: usage.rows, quota: quota.rows[0] ?? null };
  });
});

app.get('/v1/audit', async (req, reply) => {
  const p = await tenant(req, reply); if (!p) return;
  return withTenant(p.tenantId, async (tx) => {
    const r = await tx.query('SELECT actor, action, target, at FROM audit_log ORDER BY at DESC LIMIT 100');
    return r.rows;
  });
});

// Billing: create a Stripe customer + metered subscription for the tenant (test mode).
app.post('/v1/billing/subscribe', async (req, reply) => {
  const p = await tenant(req, reply); if (!p) return;
  if (!stripeEnabled()) return reply.code(503).send({ error: 'billing disabled (no STRIPE_SECRET_KEY)' });
  const priceId = process.env.STRIPE_PRICE_PRO;
  if (!priceId) return reply.code(503).send({ error: 'STRIPE_PRICE_PRO not set' });
  const out = await withTenant(p.tenantId, async (tx) => {
    const t = await tx.query('SELECT name, stripe_customer_id FROM tenant');
    let customerId = t.rows[0].stripe_customer_id as string | null;
    if (!customerId) {
      customerId = await ensureCustomer(t.rows[0].name, p.email);
      await tx.query('UPDATE tenant SET stripe_customer_id = $1 WHERE id = $2', [customerId, p.tenantId]);
    }
    const subId = await startSubscription(customerId, priceId);
    await tx.query('UPDATE tenant SET stripe_subscription_id = $1, plan_id = $2 WHERE id = $3', [subId, 'pro', p.tenantId]);
    await emit(tx, p.tenantId, 'plan.changed', { actor: p.email, target: 'pro' });
    return { customerId, subscriptionId: subId };
  });
  return reply.code(201).send(out);
});

// Report the current month's usage to Stripe for metered billing (would run on a schedule in production).
app.post('/v1/billing/report-usage', async (req, reply) => {
  const p = await tenant(req, reply); if (!p) return;
  if (!stripeEnabled()) return reply.code(503).send({ error: 'billing disabled' });
  const period = new Date().toISOString().slice(0, 7);
  const out = await withTenant(p.tenantId, async (tx) => {
    const t = await tx.query('SELECT stripe_customer_id FROM tenant');
    const customerId = t.rows[0].stripe_customer_id as string | null;
    if (!customerId) throw new Error('no stripe customer; subscribe first');
    const u = await tx.query('SELECT count FROM usage_counter WHERE period = $1', [period]);
    const count = Number(u.rows[0]?.count ?? 0);
    await reportUsage(customerId, 'api_events', count);
    return { period, reported: count };
  });
  return reply.send(out);
});

// Stripe webhook: keep the tenant's subscription status in sync. Signature is verified when configured.
app.post('/v1/billing/webhook', { config: { rawBody: true } }, async (req, reply) => {
  if (!stripe) return reply.code(503).send();
  const sig = req.headers['stripe-signature'] as string | undefined;
  const whsec = process.env.STRIPE_WEBHOOK_SECRET;
  let event: Stripe.Event;
  try {
    const raw = (req as unknown as { rawBody?: Buffer }).rawBody ?? Buffer.from(JSON.stringify(req.body));
    event = whsec && sig ? stripe.webhooks.constructEvent(raw, sig, whsec) : (req.body as Stripe.Event);
  } catch (e) { return reply.code(400).send({ error: `signature: ${(e as Error).message}` }); }
  if (event.type.startsWith('customer.subscription')) {
    const sub = event.data.object as Stripe.Subscription;
    const status = sub.status === 'active' || sub.status === 'trialing' ? 'active' : 'suspended';
    await pool.query('UPDATE tenant SET status = $1 WHERE stripe_subscription_id = $2', [status, sub.id]);
  }
  return reply.send({ received: true });
});

const port = Number(process.env.PORT ?? 8080);
app.listen({ host: '0.0.0.0', port }).catch((e) => { app.log.error(e); process.exit(1); });
