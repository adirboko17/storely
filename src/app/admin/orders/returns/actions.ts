"use server";

import { createSupabaseServerClient } from "@/lib/supabase/server";

export type RefundOrder = {
  orderNumber: number;
  createdAt: string;
  name: string;
  email: string;
  total: number;
  refunded: number;
  remaining: number;
  status: string;
};

function storeId(value: string) {
  return /^[0-9a-f-]{36}$/i.test(value) ? value : "";
}

function money(value: unknown) {
  const amount = typeof value === "number" ? value : Number(value);
  return Number.isFinite(amount) ? Math.round(amount * 100) / 100 : 0;
}

function readable(message: string) {
  if (message.includes("forbidden") || message.includes("42501")) return "אין הרשאה לזכות את ההזמנה";
  return "הזיכוי נכשל";
}

export async function loadStoreRefunds(targetStore: string): Promise<{ orders: RefundOrder[] } | { error: string }> {
  const id = storeId(targetStore);
  if (!id) return { error: "החנות לא נמצאה" };
  const supabase = await createSupabaseServerClient();
  const { data, error } = await supabase.rpc("list_store_refunds", { target_store: id });
  if (error) return { error: readable(error.message) };
  const rows = data && typeof data === "object" && Array.isArray((data as { orders?: unknown }).orders)
    ? (data as { orders: unknown[] }).orders
    : [];
  const orders = rows.flatMap((item) => {
    if (!item || typeof item !== "object") return [];
    const row = item as Record<string, unknown>;
    const orderNumber = Number(row.orderNumber);
    if (!Number.isInteger(orderNumber)) return [];
    return [{
      orderNumber,
      createdAt: typeof row.createdAt === "string" ? row.createdAt : "",
      name: typeof row.name === "string" ? row.name : "",
      email: typeof row.email === "string" ? row.email : "",
      total: money(row.total),
      refunded: money(row.refunded),
      remaining: money(row.remaining),
      status: typeof row.status === "string" ? row.status : "paid",
    }];
  });
  return { orders };
}

export type RefundInfo = {
  hyp: boolean;
  total: number;
  refunded: number;
  refunds: Array<{ amount: number; reason: string; manual: boolean; at: string }>;
};

export async function loadRefundInfo(targetStore: string, orderNumber: number): Promise<RefundInfo | { error: string }> {
  const id = storeId(targetStore);
  if (!id || !Number.isInteger(orderNumber)) return { error: "ההזמנה לא נמצאה" };
  const supabase = await createSupabaseServerClient();
  const { data, error } = await supabase.rpc("store_order_refund_info", { target_store: id, order_no: orderNumber });
  if (error) return { error: readable(error.message) };
  const row = data && typeof data === "object" ? data as Record<string, unknown> : null;
  if (!row) return { error: "ההזמנה לא נמצאה" };
  const refunds = Array.isArray(row.refunds) ? row.refunds : [];
  return {
    hyp: row.hyp === true,
    total: money(row.total),
    refunded: money(row.refunded),
    refunds: refunds.flatMap((item) => {
      if (!item || typeof item !== "object") return [];
      const entry = item as Record<string, unknown>;
      return [{
        amount: money(entry.amount),
        reason: typeof entry.reason === "string" ? entry.reason : "",
        manual: entry.manual === true,
        at: typeof entry.at === "string" ? entry.at : "",
      }];
    }),
  };
}

export async function refundStoreOrder(
  targetStore: string,
  orderNumber: number,
  amount: number,
  options: { reason?: string; restock?: Array<{ line: number; quantity: number }>; manual?: boolean } = {},
): Promise<{ refunded: number; remaining: number; status: string; text: string } | { error: string }> {
  const id = storeId(targetStore);
  if (!id || !Number.isInteger(orderNumber) || !(amount > 0)) return { error: "הסכום לזיכוי לא תקין" };
  const restock = (options.restock ?? []).filter((item) => Number.isInteger(item.line) && item.line >= 0 && Number.isInteger(item.quantity) && item.quantity > 0);
  const supabase = await createSupabaseServerClient();
  const { data, error } = await supabase.rpc("refund_store_order", {
    target_store: id,
    order_number: orderNumber,
    amount: Math.round(amount * 100) / 100,
    reason: (options.reason ?? "").trim().slice(0, 300),
    restock,
    manual: options.manual === true,
  });
  if (error) return { error: readable(error.message) };
  const row = data && typeof data === "object" ? data as Record<string, unknown> : null;
  if (!row || row.ok !== true) {
    return { error: typeof row?.reason === "string" ? row.reason : "Hyp לא אישר את הזיכוי" };
  }
  return {
    refunded: money(row.refunded),
    remaining: money(row.remaining),
    status: typeof row.status === "string" ? row.status : "refunded",
    text: typeof row.text === "string" ? row.text : "",
  };
}
