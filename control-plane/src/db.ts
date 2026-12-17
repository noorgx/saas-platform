// Database access as the RLS-enforced application role (saas_app). Every tenant-scoped query runs inside
// withTenant: a transaction that first sets app.tenant_id, so RLS confines it to that tenant. Pre-tenant
// lookups (resolve_user, resolve_api_key, provision_tenant) are SECURITY DEFINER functions.
import pg from 'pg';

export const pool = new pg.Pool({ connectionString: process.env.DATABASE_URL, max: 20 });

export type Tx = pg.PoolClient;

// Run fn in a transaction scoped to one tenant. SET LOCAL ties the setting to this transaction only.
export async function withTenant<T>(tenantId: string, fn: (tx: Tx) => Promise<T>): Promise<T> {
  const client = await pool.connect();
  try {
    await client.query('BEGIN');
    await client.query('SELECT set_config($1, $2, true)', ['app.tenant_id', tenantId]);
    const out = await fn(client);
    await client.query('COMMIT');
    return out;
  } catch (e) {
    await client.query('ROLLBACK');
    throw e;
  } finally {
    client.release();
  }
}

// Write a domain event to the outbox in the same transaction as a change (audit trail, exactly-once relay).
export async function emit(tx: Tx, tenantId: string, eventType: string, payload: unknown): Promise<void> {
  await tx.query(
    `INSERT INTO outbox (tenant_id, aggregate, event_type, payload) VALUES ($1, 'control-plane', $2, $3)`,
    [tenantId, eventType, JSON.stringify(payload)],
  );
}
