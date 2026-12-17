import { auth } from '@/auth';
import { NextRequest } from 'next/server';

const CP = process.env.CONTROL_PLANE_URL ?? 'http://control-plane:8080';

async function proxy(req: NextRequest, path: string[]) {
  const session = await auth();
  const token = (session as { accessToken?: string } | null)?.accessToken;
  if (!token) return new Response(JSON.stringify({ error: 'not signed in' }), { status: 401 });
  const body = req.method === 'GET' || req.method === 'DELETE' ? undefined : await req.text();
  const r = await fetch(`${CP}/${path.join('/')}${req.nextUrl.search}`, {
    method: req.method,
    // Forward the caller's content type: labelling every body as JSON made form posts fail with 400.
    headers: { authorization: `Bearer ${token}`, ...(body ? { 'content-type': req.headers.get('content-type') ?? 'application/json' } : {}) },
    body,
  });
  return new Response(await r.text(), { status: r.status, headers: { 'content-type': 'application/json' } });
}

export async function GET(req: NextRequest, ctx: { params: Promise<{ path: string[] }> }) { return proxy(req, (await ctx.params).path); }
export async function POST(req: NextRequest, ctx: { params: Promise<{ path: string[] }> }) { return proxy(req, (await ctx.params).path); }
export async function DELETE(req: NextRequest, ctx: { params: Promise<{ path: string[] }> }) { return proxy(req, (await ctx.params).path); }
