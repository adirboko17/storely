import { getStoreIdentity } from "@/data/live/store-identity";
import { createSupabaseBrowserClient } from "@/lib/supabase/browser";

export type EmailDeliveryStatus = {
  connected: boolean;
  marketing: boolean;
  fromEmail: string;
  fromName: string;
  hint: string;
  keyScope: "unknown" | "full" | "sending" | "invalid";
  domain: string;
  domainStatus: string;
  tracking: boolean;
  webhook: boolean;
  lastError: string;
  checkedAt: string | null;
};

export type SmsDeliveryStatus = {
  connected: boolean;
  sender: string;
  hint: string;
  keyStatus: "unknown" | "ok" | "invalid";
  credits: number | null;
  lastError: string;
  checkedAt: string | null;
};

export type MailStepStats = { stepKey: string; sent: number; delivered: number; opened: number; clicked: number; bounced: number; unsubscribed: number; orders: number; revenue: number };

export type MailFlowStats = {
  flowId: string;
  sent: number;
  smsSent: number;
  delivered: number;
  opened: number;
  clicked: number;
  bounced: number;
  complained: number;
  unsubscribed: number;
  orders: number;
  revenue: number;
  pending: number;
  steps: MailStepStats[];
};

export type MailStats = {
  days: number;
  flows: MailFlowStats[];
  totals: { sent: number; smsSent: number; opened: number; clicked: number; orders: number; revenue: number };
};

function text(value: unknown) {
  return typeof value === "string" ? value : "";
}

function count(value: unknown) {
  const number = Number(value);
  return Number.isFinite(number) ? number : 0;
}

function record(value: unknown) {
  return value && typeof value === "object" ? (value as Record<string, unknown>) : {};
}

export function parseEmailDelivery(value: unknown): EmailDeliveryStatus {
  const row = record(value);
  const scope = text(row.keyScope);
  return {
    connected: row.connected === true,
    marketing: row.marketing === true,
    fromEmail: text(row.fromEmail),
    fromName: text(row.fromName),
    hint: text(row.hint).slice(-4),
    keyScope: scope === "full" || scope === "sending" || scope === "invalid" ? scope : "unknown",
    domain: text(row.domain),
    domainStatus: text(row.domainStatus) || "unknown",
    tracking: row.tracking === true,
    webhook: row.webhook === true,
    lastError: text(row.lastError),
    checkedAt: text(row.checkedAt) || null,
  };
}

function parseStep(value: unknown): MailStepStats {
  const row = record(value);
  return {
    stepKey: text(row.stepKey),
    sent: count(row.sent),
    delivered: count(row.delivered),
    opened: count(row.opened),
    clicked: count(row.clicked),
    bounced: count(row.bounced),
    unsubscribed: count(row.unsubscribed),
    orders: count(row.orders),
    revenue: count(row.revenue),
  };
}

export function parseMailStats(value: unknown): MailStats {
  const row = record(value);
  const totals = record(row.totals);
  return {
    days: count(row.days) || 30,
    flows: Array.isArray(row.flows)
      ? row.flows.map((item) => {
          const flow = record(item);
          return {
            flowId: text(flow.flowId),
            sent: count(flow.sent),
            smsSent: count(flow.smsSent),
            delivered: count(flow.delivered),
            opened: count(flow.opened),
            clicked: count(flow.clicked),
            bounced: count(flow.bounced),
            complained: count(flow.complained),
            unsubscribed: count(flow.unsubscribed),
            orders: count(flow.orders),
            revenue: count(flow.revenue),
            pending: count(flow.pending),
            steps: Array.isArray(flow.steps) ? flow.steps.map(parseStep) : [],
          };
        })
      : [],
    totals: {
      sent: count(totals.sent),
      smsSent: count(totals.smsSent),
      opened: count(totals.opened),
      clicked: count(totals.clicked),
      orders: count(totals.orders),
      revenue: count(totals.revenue),
    },
  };
}

type EmailRpc = "store_email_status" | "connect_store_email" | "refresh_store_email" | "disconnect_store_email";

export async function emailDeliveryRpc(fn: EmailRpc, args: Record<string, unknown> = {}) {
  const storeId = getStoreIdentity().storeId;
  if (!storeId) throw new Error("החנות לא נטענה");
  const { data, error } = await createSupabaseBrowserClient().rpc(fn, { target_store: storeId, ...args });
  if (error) throw new Error(error.message.includes("forbidden") ? "אין הרשאה לשנות את חיבור המייל" : error.message);
  return parseEmailDelivery(data);
}

export function parseSmsDelivery(value: unknown): SmsDeliveryStatus {
  const row = record(value);
  const status = text(row.keyStatus);
  const credits = Number(row.credits);
  return {
    connected: row.connected === true,
    sender: text(row.sender),
    hint: text(row.hint).slice(-4),
    keyStatus: status === "ok" || status === "invalid" ? status : "unknown",
    credits: row.credits === null || row.credits === undefined || !Number.isFinite(credits) ? null : credits,
    lastError: text(row.lastError),
    checkedAt: text(row.checkedAt) || null,
  };
}

type SmsRpc = "store_sms_status" | "connect_store_sms" | "refresh_store_sms" | "disconnect_store_sms";

export async function smsDeliveryRpc(fn: SmsRpc, args: Record<string, unknown> = {}) {
  const storeId = getStoreIdentity().storeId;
  if (!storeId) throw new Error("החנות לא נטענה");
  const { data, error } = await createSupabaseBrowserClient().rpc(fn, { target_store: storeId, ...args });
  if (error) throw new Error(error.message.includes("forbidden") ? "אין הרשאה לשנות את חיבור ה-SMS" : error.message);
  return parseSmsDelivery(data);
}

export async function loadMailStats(periodDays = 30) {
  const storeId = getStoreIdentity().storeId;
  if (!storeId) return null;
  const { data, error } = await createSupabaseBrowserClient().rpc("store_mail_stats", { target_store: storeId, period_days: periodDays });
  if (error) return null;
  return parseMailStats(data);
}

export type FlowInsights = {
  entered: Map<string, { entered: number; stopped: number }>;
  waiting: Map<string, number>;
  branches: Map<string, Record<string, number>>;
};

/** Keys for waiting and branches are `${flowId}:${stepKey}`. */
export async function loadFlowInsights(periodDays = 30): Promise<FlowInsights | null> {
  const storeId = getStoreIdentity().storeId;
  if (!storeId) return null;
  const { data, error } = await createSupabaseBrowserClient().rpc("store_flow_insights", { target_store: storeId, period_days: periodDays });
  if (error) return null;
  const row = record(data);
  const list = (value: unknown) => (Array.isArray(value) ? value.map(record) : []);
  const insights: FlowInsights = { entered: new Map(), waiting: new Map(), branches: new Map() };
  for (const item of list(row.flows)) insights.entered.set(text(item.flowId), { entered: count(item.entered), stopped: count(item.stopped) });
  for (const item of list(row.waiting)) insights.waiting.set(`${text(item.flowId)}:${text(item.stepKey)}`, count(item.count));
  for (const item of list(row.branches)) {
    const key = `${text(item.flowId)}:${text(item.stepKey)}`;
    insights.branches.set(key, { ...(insights.branches.get(key) ?? {}), [text(item.branch)]: count(item.count) });
  }
  return insights;
}

export function rate(part: number, whole: number) {
  if (!whole) return "—";
  return `${Math.round((part / whole) * 1000) / 10}%`;
}
