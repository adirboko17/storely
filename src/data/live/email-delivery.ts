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
  trackingHost: string;
  trackingRecord: string;
  trackingValue: string;
  trackingStatus: string;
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
    trackingHost: text(row.trackingHost),
    trackingRecord: text(row.trackingRecord),
    trackingValue: text(row.trackingValue),
    trackingStatus: text(row.trackingStatus),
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

export type MarketingOverview = {
  days: number;
  revenue: { total: number; automations: number; campaigns: number; orders: number };
  storeRevenue: { total: number; orders: number };
  messages: { email: number; sms: number; opened: number; clicked: number; unsubscribed: number };
  waiting: number;
  subscribers: { email: number; sms: number };
  movement: { emailJoined: number; emailLeft: number; smsJoined: number; smsLeft: number };
  sources: Array<{ source: string; joined: number }>;
  daily: Array<{ day: string; revenue: number; sent: number }>;
};

export async function loadMarketingOverview(periodDays = 30): Promise<MarketingOverview | null> {
  const storeId = getStoreIdentity().storeId;
  if (!storeId) return null;
  const { data, error } = await createSupabaseBrowserClient().rpc("store_marketing_overview", { target_store: storeId, period_days: periodDays });
  if (error) return null;
  const row = record(data);
  const part = (key: string) => record(row[key]);
  const list = (value: unknown) => (Array.isArray(value) ? value.map(record) : []);
  const revenue = part("revenue");
  const sales = part("storeRevenue");
  const messages = part("messages");
  const subscribers = part("subscribers");
  const movement = part("movement");
  return {
    days: count(row.days) || periodDays,
    revenue: { total: count(revenue.total), automations: count(revenue.automations), campaigns: count(revenue.campaigns), orders: count(revenue.orders) },
    storeRevenue: { total: count(sales.total), orders: count(sales.orders) },
    messages: { email: count(messages.email), sms: count(messages.sms), opened: count(messages.opened), clicked: count(messages.clicked), unsubscribed: count(messages.unsubscribed) },
    waiting: count(row.waiting),
    subscribers: { email: count(subscribers.email), sms: count(subscribers.sms) },
    movement: { emailJoined: count(movement.emailJoined), emailLeft: count(movement.emailLeft), smsJoined: count(movement.smsJoined), smsLeft: count(movement.smsLeft) },
    sources: list(row.sources).map((item) => ({ source: text(item.source), joined: count(item.joined) })),
    daily: list(row.daily).map((item) => ({ day: text(item.day), revenue: count(item.revenue), sent: count(item.sent) })),
  };
}

export type BabyAudience = {
  pregnant: number;
  born: number;
  /** `delta` is the baby date minus today, in days. */
  days: Array<{ delta: number; born: boolean; count: number }>;
};

export async function loadBabyAudience(): Promise<BabyAudience | null> {
  const storeId = getStoreIdentity().storeId;
  if (!storeId) return null;
  const { data, error } = await createSupabaseBrowserClient().rpc("store_baby_audience", { target_store: storeId });
  if (error) return null;
  const row = record(data);
  return {
    pregnant: count(row.pregnant),
    born: count(row.born),
    days: Array.isArray(row.days) ? row.days.map(record).map((item) => ({ delta: count(item.delta), born: item.born === true, count: count(item.count) })) : [],
  };
}

/** How many customers reach this pregnancy week, or this age after the birth, in the next `window` days. */
export function babyReachCount(audience: BabyAudience, kind: "pregnancy" | "born", amount: number, window = 30) {
  const from = kind === "pregnancy" ? (40 - amount) * 7 : -amount;
  return audience.days
    .filter((item) => item.delta >= from && item.delta < from + window && (kind === "born" || !item.born))
    .reduce((sum, item) => sum + item.count, 0);
}

export type OrderAlerts = { owners: string[]; extra: string[]; ready: boolean };

function parseOrderAlerts(value: unknown): OrderAlerts {
  const row = record(value);
  const list = (item: unknown) => (Array.isArray(item) ? item.map(text).filter(Boolean) : []);
  return { owners: list(row.owners), extra: list(row.extra), ready: row.ready === true };
}

async function orderAlertsRpc(fn: string, args: Record<string, unknown> = {}) {
  const storeId = getStoreIdentity().storeId;
  if (!storeId) throw new Error("החנות עוד לא נטענה");
  const { data, error } = await createSupabaseBrowserClient().rpc(fn, { target_store: storeId, ...args });
  if (error) throw new Error(error.message || "הפעולה נכשלה");
  return data;
}

export async function loadOrderAlerts() {
  return parseOrderAlerts(await orderAlertsRpc("store_order_alerts"));
}

export async function saveOrderAlerts(emails: string[]) {
  return parseOrderAlerts(await orderAlertsRpc("save_store_order_alerts", { emails }));
}

export async function sendTestOrderAlert() {
  const row = record(await orderAlertsRpc("send_test_order_alert"));
  return { sent: count(row.sent), order: count(row.order) };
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
