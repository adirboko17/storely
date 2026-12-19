import { createSupabasePublicClient } from "@/lib/supabase/service";

const STORE_ID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function reply(status: number) {
  return new Response(null, { status, headers: { "Cache-Control": "no-store" } });
}

export async function POST(request: Request, { params }: { params: Promise<{ store: string }> }) {
  const { store } = await params;
  if (!STORE_ID.test(store)) return reply(404);
  const payload = await request.text();
  if (payload.length > 200_000) return reply(413);
  const { data, error } = await createSupabasePublicClient().rpc("record_resend_event", {
    target_store: store,
    message_id: request.headers.get("svix-id") ?? "",
    message_timestamp: request.headers.get("svix-timestamp") ?? "",
    message_signature: request.headers.get("svix-signature") ?? "",
    payload,
  });
  if (error) return reply(503);
  const record = data && typeof data === "object" ? (data as { ok?: unknown }) : null;
  return reply(record?.ok === true ? 200 : 400);
}
