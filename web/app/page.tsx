import { auth, signIn, signOut } from '@/auth';
import { cookies } from 'next/headers';
import { redirect } from 'next/navigation';

async function dismissNewKey() {
  'use server';
  (await cookies()).delete('new_api_key');
  redirect('/');
}

async function cp(path: string, token: string) {
  const base = process.env.CONTROL_PLANE_URL ?? 'http://control-plane:8080';
  const r = await fetch(`${base}${path}`, { headers: { authorization: `Bearer ${token}` }, cache: 'no-store' });
  return r.ok ? r.json() : null;
}

export default async function Home() {
  const session = await auth();
  const token = (session as { accessToken?: string } | null)?.accessToken;
  if (!token) {
    return (
      <>
        <header><b>SaaS platform</b><span className="muted">multi-tenant reference</span></header>
        <main>
          <div className="card wide" style={{ textAlign: 'center', padding: '48px' }}>
            <h2>Sign in</h2>
            <p className="muted">Authenticate with Keycloak to view your tenant dashboard.</p>
            <form action={async () => { 'use server'; await signIn(process.env.DEV_AUTH === '1' ? 'credentials' : 'keycloak', { redirectTo: '/' }); }}>
              <button type="submit">Sign in</button>
            </form>
          </div>
        </main>
      </>
    );
  }

  const me = await cp('/v1/me', token);
  if (!me) redirect('/signup');
  const usage = await cp('/v1/usage', token);
  const keys = (await cp('/v1/keys', token)) ?? [];
  const audit = (await cp('/v1/audit', token)) ?? [];
  const used = usage?.quota?.used ?? 0;
  const limit = usage?.quota?.quota_limit ?? 1;
  const pct = Math.min(100, Math.round((used / limit) * 100));
  const newKey = (await cookies()).get('new_api_key')?.value;

  return (
    <>
      <header>
        <b>SaaS platform</b>
        <span className="pill">{me.tenant.slug}</span>
        <span className="muted">plan: {me.tenant.plan_id}</span>
        <span className="right muted">{me.user.email} ({me.user.role})</span>
        <form action={async () => { 'use server'; await signOut({ redirectTo: '/' }); }}><button className="btn ghost" type="submit">Sign out</button></form>
      </header>
      <main>
        {newKey ? (
          <div className="card wide notice" role="status">
            <h2>Your first API key</h2>
            <p>Store it now; it is not shown again.</p>
            <p><code>{newKey}</code></p>
            <form action={dismissNewKey}><button type="submit">I have stored it</button></form>
          </div>
        ) : null}
        <div className="card">
          <h2>Usage this month</h2>
          <div className="stat">{used.toLocaleString()} <span className="muted" style={{ fontSize: 14 }}>/ {limit.toLocaleString()} events</span></div>
          <div className="bar"><span style={{ width: `${pct}%` }} /></div>
          <p className="muted">{pct}% of the {me.tenant.plan_id} quota used.</p>
        </div>
        <div className="card">
          <h2>Tenant</h2>
          <table><tbody>
            <tr><th>Name</th><td>{me.tenant.name}</td></tr>
            <tr><th>Slug</th><td><code>{me.tenant.slug}</code></td></tr>
            <tr><th>Status</th><td>{me.tenant.status}</td></tr>
          </tbody></table>
        </div>
        <div className="card wide">
          <h2>API keys</h2>
          <table>
            <thead><tr><th>Prefix</th><th>Name</th><th>Created</th><th>Last used</th><th>Status</th></tr></thead>
            <tbody>
              {keys.map((k: Record<string, string>) => (
                <tr key={k.prefix}>
                  <td><code>{k.prefix}</code></td><td>{k.name}</td>
                  <td className="muted">{new Date(k.created_at).toLocaleDateString()}</td>
                  <td className="muted">{k.last_used_at ? new Date(k.last_used_at).toLocaleString() : '-'}</td>
                  <td>{k.revoked_at ? <span className="muted">revoked</span> : <span className="pill">active</span>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <div className="card wide">
          <h2>Audit log <span className="muted" style={{ textTransform: 'none' }}>(CQRS read model, built from the outbox)</span></h2>
          <table>
            <thead><tr><th>When</th><th>Actor</th><th>Action</th><th>Target</th></tr></thead>
            <tbody>
              {audit.map((a: Record<string, string>, i: number) => (
                <tr key={i}><td className="muted">{new Date(a.at).toLocaleString()}</td><td>{a.actor}</td><td><code>{a.action}</code></td><td className="muted">{a.target ?? '-'}</td></tr>
              ))}
            </tbody>
          </table>
        </div>
      </main>
    </>
  );
}
