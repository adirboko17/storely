"use server";

import { createSupabasePublicClient } from "@/lib/supabase/service";

export async function confirmSmsUnsubscribe(code: string): Promise<{ ok: boolean }> {
  if (!/^[A-Za-z0-9]{6,16}$/.test(code)) return { ok: false };
  const { data, error } = await createSupabasePublicClient().rpc("unsubscribe_sms", { link_code: code });
  if (error) return { ok: false };
  const record = data && typeof data === "object" ? (data as { ok?: unknown }) : null;
  return { ok: record?.ok === true };
}
