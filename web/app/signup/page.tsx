import { auth } from '@/auth';

// Minimal signup for a verified-but-tenantless user. Posts to the control plane through the proxy.
export default async function Signup() {
  const session = await auth();
  const email = (session?.user?.email as string) ?? 'you';
  return (
    <>
      <header><b>SaaS platform</b><span className="muted">create your workspace</span></header>
      <main>
        <div className="card wide" style={{ maxWidth: 520, margin: '0 auto' }}>
          <h2>Create your workspace</h2>
          <p className="muted">Signed in as {email}. Pick a name and a URL slug.</p>
          <form method="post" action="/api/cp/v1/signup">
            <p><input name="name" placeholder="Acme Inc" required style={{ width: '100%', padding: 8 }} /></p>
            <p><input name="slug" placeholder="acme" pattern="[a-z][a-z0-9-]{1,38}[a-z0-9]" required style={{ width: '100%', padding: 8 }} /></p>
            <button type="submit">Create workspace</button>
          </form>
        </div>
      </main>
    </>
  );
}
