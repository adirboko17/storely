import { createSupabasePublicClient } from "@/lib/supabase/service";

const TOKEN = /^[0-9a-f]+\.[0-9a-f]{32}$/;

export async function POST(_request: Request, { params }: { params: Promise<{ token: string }> }) {
  const { token } = await params;
  if (!TOKEN.test(token) || token.length > 653) return new Response(null, { status: 404 });
  const { data, error } = await createSupabasePublicClient().rpc("unsubscribe_email", { token });
  if (error) return new Response(null, { status: 503 });
  const record = data && typeof data === "object" ? (data as { ok?: unknown }) : null;
  return new Response(null, { status: record?.ok === true ? 200 : 404, headers: { "Cache-Control": "no-store" } });
}

export async function GET(request: Request, { params }: { params: Promise<{ token: string }> }) {
  const { token } = await params;
  return Response.redirect(new URL(`/u/${encodeURIComponent(token)}`, request.url), 303);
}
