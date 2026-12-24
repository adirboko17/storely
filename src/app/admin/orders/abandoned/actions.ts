"use server";

import { createSupabaseServerClient } from "@/lib/supabase/server";

export type HeldDecision = "order" | "dismiss";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export async function resolveHeldPayment(
  targetStore: string,
  paymentId: string,
  decision: HeldDecision,
): Promise<{ orderNumber: string } | { error: string }> {
  if (!UUID.test(targetStore) || !UUID.test(paymentId) || (decision !== "order" && decision !== "dismiss")) {
    return { error: "התשלום לא נמצא" };
  }
  const supabase = await createSupabaseServerClient();
  const { data, error } = await supabase.rpc("resolve_store_held_payment", {
    target_store: targetStore,
    payment_id: paymentId,
    decision,
  });
  if (error) {
    return { error: error.message.includes("forbidden") || error.message.includes("42501") ? "אין הרשאה לטפל בתשלום" : "הפעולה נכשלה" };
  }
  const row = data && typeof data === "object" ? data as Record<string, unknown> : null;
  if (!row || row.ok !== true) {
    if (typeof row?.detail === "string" && row.detail) return { error: `שמירת ההזמנה נכשלה: ${row.detail}` };
    if (row?.received === true) return { error: "שמירת ההזמנה נכשלה" };
    return { error: typeof row?.reason === "string" ? row.reason : "הפעולה נכשלה" };
  }
  const orderNumber = row.orderNumber;
  return { orderNumber: typeof orderNumber === "string" || typeof orderNumber === "number" ? String(orderNumber) : "" };
}
