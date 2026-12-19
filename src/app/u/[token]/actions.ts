"use server";

import { createSupabasePublicClient } from "@/lib/supabase/service";

export async function confirmUnsubscribe(token: string): Promise<{ ok: boolean }> {
  if (!/^[0-9a-f]+\.[0-9a-f]{32}$/.test(token) || token.length > 653) return { ok: false };
  const { data, error } = await createSupabasePublicClient().rpc("unsubscribe_email", { token });
  if (error) return { ok: false };
  const record = data && typeof data === "object" ? (data as { ok?: unknown }) : null;
  return { ok: record?.ok === true };
}
