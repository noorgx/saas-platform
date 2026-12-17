import { auth } from '@/auth';
import { cookies } from 'next/headers';
import { redirect } from 'next/navigation';

const CP = process.env.CONTROL_PLANE_URL ?? 'http://control-plane:8080';

// Creates the tenant through the control plane as the signed-in user. The first API key comes back once, so
// it rides to the dashboard in a short-lived httpOnly cookie (never in the URL) and is shown there one time.
async function createWorkspace(formData: FormData) {
  'use server';
  const session = await auth();
  const token = (session as { accessToken?: string } | null)?.accessToken;
  if (!token) redirect('/');
  const r = await fetch(`${CP}/v1/signup`, {
    method: 'POST',
    headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' },
    body: JSON.stringify({ name: String(formData.get('name') ?? ''), slug: String(formData.get('slug') ?? '') }),
    cache: 'no-store',
  });
  const body = (await r.json().catch(() => ({}))) as { apiKey?: string; error?: string; message?: string };
  if (!r.ok || !body.apiKey) {
    redirect(`/signup?error=${encodeURIComponent(body.error ?? body.message ?? `signup failed (${r.status})`)}`);
  }
  (await cookies()).set('new_api_key', body.apiKey!, { httpOnly: true, sameSite: 'strict', path: '/', maxAge: 300 });
  redirect('/');
}

export default async function Signup({ searchParams }: { searchParams: Promise<{ error?: string }> }) {
  const session = await auth();
  const email = (session?.user?.email as string) ?? 'you';
  const { error } = await searchParams;
  return (
    <>
      <header><b>SaaS platform</b><span className="muted">create your workspace</span></header>
      <main>
        <div className="card wide" style={{ maxWidth: 520, margin: '0 auto' }}>
          <h2>Create your workspace</h2>
          <p className="muted">Signed in as {email}. Pick a name and a URL slug.</p>
          {error ? <p className="error" role="alert">{error}</p> : null}
          <form action={createWorkspace}>
            <p><input name="name" placeholder="Acme Inc" required style={{ width: '100%', padding: 8 }} /></p>
            <p><input name="slug" placeholder="acme" pattern="[a-z][a-z0-9-]{1,38}[a-z0-9]" required style={{ width: '100%', padding: 8 }} /></p>
            <button type="submit">Create workspace</button>
          </form>
        </div>
      </main>
    </>
  );
}
