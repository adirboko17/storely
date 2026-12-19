import { createSupabasePublicClient } from "@/lib/supabase/service";

const CODE = /^[A-Za-z0-9]{6,16}$/;
const PREVIEW_BOTS = /facebookexternalhit|facebot|twitterbot|whatsapp|telegrambot|slackbot|discordbot|linkedinbot|skypeuripreview|googlebot|bingbot|bot\b|crawler|spider|preview/i;

export async function GET(request: Request, { params }: { params: Promise<{ code: string }> }) {
  const { code } = await params;
  const home = new URL("/", request.url);
  if (!CODE.test(code)) return Response.redirect(home, 302);
  const counted = request.method === "GET" && !PREVIEW_BOTS.test(request.headers.get("user-agent") ?? "");
  const { data, error } = await createSupabasePublicClient().rpc("follow_marketing_link", { link_code: code, counted });
  const record = !error && data && typeof data === "object" ? (data as { ok?: unknown; kind?: unknown; target?: unknown }) : null;
  if (record?.ok === true && record.kind === "click" && typeof record.target === "string" && /^https?:\/\//.test(record.target)) {
    return new Response(null, { status: 302, headers: { Location: record.target, "Cache-Control": "no-store", "Referrer-Policy": "no-referrer" } });
  }
  if (record?.ok === true && record.kind === "unsubscribe") return Response.redirect(new URL(`/s/${code}`, request.url), 302);
  return Response.redirect(home, 302);
}
