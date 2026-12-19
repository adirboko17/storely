"use client";

import Link from "next/link";
import { useEffect, useState, useSyncExternalStore } from "react";
import { darkButton, softButton } from "@/components/admin/orders/chrome";
import { emailDeliveryRpc, loadMailStats, loadMarketingOverview, rate, smsDeliveryRpc, type EmailDeliveryStatus, type MailStats, type MarketingOverview, type SmsDeliveryStatus } from "@/data/live/email-delivery";
import { getStoreIdentity, getStoreIdentityVersion, subscribeStoreIdentity } from "@/data/live/store-identity";
import { getMarketingVersion, listFlows, subscribeMarketing, triggerTitle } from "@/data/mock/marketing-session";
import { formatInteger, formatMoney0 } from "@/lib/formatting/money";
import { campaignStatusLabel, channelName, listCampaigns, loadCampaignStats, type CampaignStats, type MarketingCampaign } from "@/lib/marketing/campaigns";
import { listPopups, type StorePopup } from "@/lib/marketing/popups";
import { loadQuiz } from "@/lib/marketing/quiz";

const PERIODS = [
  { days: 7, label: "7 ימים" },
  { days: 30, label: "30 יום" },
  { days: 90, label: "90 יום" },
] as const;

const SOURCES: Record<string, string> = {
  wix: "ייבוא מ-Wix",
  checkout: "בקופה",
  popup: "פופאפ",
  quiz: "שאלון",
  account: "הרשמה לאתר",
  admin_customer_flag: "סימון ידני בניהול",
  import: "ייבוא",
  other: "אחר",
};

const card = "rounded-[14px] bg-white shadow-[0_0_0_1px_rgba(0,0,0,.08)]";

type Loaded = {
  overview: MarketingOverview | null;
  mail: MailStats | null;
  email: EmailDeliveryStatus | null;
  sms: SmsDeliveryStatus | null;
  campaigns: MarketingCampaign[];
  campaignStats: Map<string, CampaignStats>;
  popups: StorePopup[];
  quizLive: boolean;
};

function shortDay(day: string) {
  const [, month, date] = day.split("-");
  return month && date ? `${Number(date)}.${Number(month)}` : day;
}

function RevenueChart({ daily }: { daily: MarketingOverview["daily"] }) {
  const top = Math.max(0, ...daily.map((item) => item.revenue));
  const sent = daily.reduce((sum, item) => sum + item.sent, 0);
  if (!top && !sent) return <div className="grid h-[140px] place-items-center text-sm text-[#616161]">עוד אין שליחות או הכנסות בתקופה הזו.</div>;
  const busiest = Math.max(1, ...daily.map((item) => item.sent));
  return (
    <div>
      <div className="flex h-[140px] items-end gap-[3px]" dir="ltr">
        {daily.map((item) => (
          <div key={item.day} className="flex h-full min-w-0 flex-1 flex-col justify-end" title={`${shortDay(item.day)} · ${formatMoney0(item.revenue)} · ${formatInteger(item.sent)} הודעות`}>
            {top ? (
              <div className="rounded-t-[3px] bg-[#1a1a1a]" style={{ height: `${Math.max(item.revenue ? 4 : 0, (item.revenue / top) * 100)}%` }} />
            ) : (
              <div className="rounded-t-[3px] bg-[#c9c9c9]" style={{ height: `${Math.max(item.sent ? 4 : 0, (item.sent / busiest) * 100)}%` }} />
            )}
          </div>
        ))}
      </div>
      <div className="mt-1.5 flex justify-between text-xs text-[#8a8a8a]" dir="ltr">
        <span>{shortDay(daily[0]?.day ?? "")}</span>
        <span>{shortDay(daily[daily.length - 1]?.day ?? "")}</span>
      </div>
      {top ? null : <p className="m-0 mt-1 text-xs text-[#616161]">עוד אין הכנסות מדיוור. העמודות מראות כמה הודעות יצאו בכל יום.</p>}
    </div>
  );
}

export function MarketingHomeScreen() {
  const [days, setDays] = useState(30);
  const [data, setData] = useState<Loaded | null>(null);
  useSyncExternalStore(subscribeMarketing, getMarketingVersion, () => 0);
  useSyncExternalStore(subscribeStoreIdentity, getStoreIdentityVersion, getStoreIdentityVersion);
  const storeId = getStoreIdentity().storeId;

  useEffect(() => {
    if (!storeId) return;
    let live = true;
    const quiet = <T,>(promise: Promise<T>, fallback: T) => promise.catch(() => fallback);
    void Promise.all([
      loadMarketingOverview(days),
      loadMailStats(days),
      quiet(emailDeliveryRpc("store_email_status"), null),
      quiet(smsDeliveryRpc("store_sms_status"), null),
      quiet(listCampaigns(), [] as MarketingCampaign[]),
      quiet(loadCampaignStats(), new Map<string, CampaignStats>()),
      quiet(listPopups(), [] as StorePopup[]),
      quiet(loadQuiz().then((result) => result.stored && result.quiz.status === "active"), false),
    ]).then(([overview, mail, email, sms, campaigns, campaignStats, popups, quizLive]) => {
      if (live) setData({ overview, mail, email, sms, campaigns, campaignStats, popups, quizLive });
    });
    return () => {
      live = false;
    };
  }, [storeId, days]);

  const flows = listFlows();
  const overview = data?.overview ?? null;
  const sent = overview ? overview.messages.email + overview.messages.sms : 0;
  const share = overview && overview.storeRevenue.total > 0 ? Math.round((overview.revenue.total / overview.storeRevenue.total) * 100) : null;
  const flowStats = (id: number) => data?.mail?.flows.find((item) => item.flowId === String(id)) ?? null;
  const topFlows = [...flows].sort((a, b) => (flowStats(b.id)?.revenue ?? 0) - (flowStats(a.id)?.revenue ?? 0) || Number(b.on) - Number(a.on)).slice(0, 5);
  const recentCampaigns = (data?.campaigns ?? []).slice(0, 5);
  const smsOn = data?.sms?.connected === true && data.sms.keyStatus !== "invalid";
  const loaded = data !== null;

  const steps = [
    { done: data?.email?.connected === true, label: "לחבר את Resend כדי לשלוח מיילים", href: "/admin/marketing/integrations", action: "לחיבור" },
    { done: smsOn, label: "לחבר את Pulseem כדי לשלוח SMS", href: "/admin/marketing/integrations", action: "לחיבור" },
    { done: flows.some((flow) => flow.on && flow.trigger === "הלקוח נטש עגלה"), label: "להפעיל אוטומציית עגלה נטושה", href: "/admin/marketing/automations", action: "לאוטומציות" },
    { done: flows.some((flow) => flow.on && flow.trigger === "לקוח נרשם לדיוור"), label: "להפעיל אוטומציית ברוכים הבאים", href: "/admin/marketing/automations", action: "לאוטומציות" },
    { done: (data?.popups ?? []).some((popup) => popup.status === "active") || data?.quizLive === true, label: "להפעיל פופאפ או שאלון שאוסף נרשמים", href: "/admin/marketing/popups", action: "לפופאפים" },
    { done: (data?.campaigns ?? []).some((campaign) => campaign.status === "sent" || campaign.status === "sending"), label: "לשלוח קמפיין ראשון", href: "/admin/marketing/campaigns", action: "לקמפיינים" },
  ];
  const doneCount = steps.filter((step) => step.done).length;

  return (
    <div className="flex min-h-full flex-col">
      <div className="mx-auto flex w-full max-w-[1100px] flex-col gap-4 px-5 py-4">
        <div className="flex flex-wrap items-center gap-2">
          <h1 className="m-0 flex-1 text-[15px] font-bold">שיווק</h1>
          <div className="flex rounded-full bg-[#ebebeb] p-0.5">
            {PERIODS.map((period) => (
              <button key={period.days} type="button" onClick={() => setDays(period.days)} className={`h-7 rounded-full border-0 px-3 text-[13px] font-semibold ${days === period.days ? "bg-white text-[#1a1a1a] shadow-[0_1px_2px_rgba(0,0,0,.08)]" : "bg-transparent text-[#616161]"}`}>{period.label}</button>
            ))}
          </div>
          <Link href="/admin/marketing/automations" className={softButton}>אוטומציה מוכנה</Link>
          <Link href="/admin/marketing/campaigns" className={darkButton}>קמפיין חדש</Link>
        </div>

        <div className={`grid overflow-hidden min-[800px]:grid-cols-4 ${card}`}>
          {([
            ["הכנסות מדיוור", overview ? formatMoney0(overview.revenue.total) : "—", overview ? (share !== null ? `${share}% מכל המכירות בתקופה` : `${formatInteger(overview.revenue.orders)} הזמנות`) : ""],
            ["הודעות שנשלחו", overview ? formatInteger(sent) : "—", overview ? `מייל ${formatInteger(overview.messages.email)} · SMS ${formatInteger(overview.messages.sms)}` : ""],
            ["אחוז הקלקה", overview ? rate(overview.messages.clicked, sent) : "—", overview ? `פתיחת מיילים ${rate(overview.messages.opened, overview.messages.email)}` : ""],
            ["מנויים לדיוור", overview ? formatInteger(overview.subscribers.email) : "—", overview ? `+${formatInteger(overview.movement.emailJoined)} / −${formatInteger(overview.movement.emailLeft)} בתקופה · SMS ${formatInteger(overview.subscribers.sms)}` : ""],
          ] as const).map(([label, value, detail]) => (
            <div key={label} className="flex flex-col gap-1 border-e border-[#ebebeb] px-[18px] py-3.5">
              <span className="text-[13px] text-[#4a4a4a]">{label}</span>
              <b className="text-lg" dir="auto">{value}</b>
              <span className="text-xs text-[#616161]" dir="auto">{detail}</span>
            </div>
          ))}
        </div>

        <div className="grid gap-4 min-[900px]:grid-cols-[minmax(0,1.6fr)_minmax(0,1fr)]">
          <section className={`flex flex-col gap-3 p-4 ${card}`}>
            <div className="flex items-baseline gap-2">
              <h2 className="m-0 flex-1 text-[15px] font-semibold">הכנסות מדיוור לפי יום</h2>
              {overview ? <span className="text-xs text-[#616161]">אוטומציות {formatMoney0(overview.revenue.automations)} · קמפיינים {formatMoney0(overview.revenue.campaigns)}</span> : null}
            </div>
            {overview ? <RevenueChart daily={overview.daily} /> : <div className="h-[140px] animate-pulse rounded-lg bg-[#f3f3f3]" />}
            <p className="m-0 text-xs leading-5 text-[#616161]">הזמנה נזקפת לדיוור כשהלקוח לחץ על הודעה ב-5 הימים שלפני הקנייה, או פתח מייל ביום שלפני.{overview?.waiting ? ` ${formatInteger(overview.waiting)} הודעות ממתינות עכשיו לשליחה.` : ""}</p>
          </section>

          <section className={`flex flex-col gap-2 p-4 ${card}`}>
            <div className="flex items-baseline gap-2">
              <h2 className="m-0 flex-1 text-[15px] font-semibold">צעדים הבאים</h2>
              {loaded ? <span className="text-xs font-semibold text-[#616161]">{doneCount} מתוך {steps.length}</span> : null}
            </div>
            <div className="h-1.5 overflow-hidden rounded-full bg-[#ebebeb]"><div className="h-full rounded-full bg-[#0c5132]" style={{ width: `${(doneCount / steps.length) * 100}%` }} /></div>
            <ul className="m-0 flex list-none flex-col p-0">
              {steps.map((step) => (
                <li key={step.label} className="flex items-center gap-2.5 border-t border-[#f1f1f1] py-2 first:border-t-0">
                  <span className="grid size-5 shrink-0 place-items-center rounded-full text-[11px] font-bold" style={step.done ? { background: "#0c5132", color: "#fff" } : { boxShadow: "inset 0 0 0 1.5px #c9c9c9" }}>{step.done ? "✓" : ""}</span>
                  <span className={`flex-1 text-sm ${step.done ? "text-[#8a8a8a] line-through" : ""}`}>{step.label}</span>
                  {step.done || !loaded ? null : <Link href={step.href} className="text-[13px] font-semibold text-[#1a1a1a]">{step.action}</Link>}
                </li>
              ))}
            </ul>
          </section>
        </div>

        <div className="grid gap-4 min-[900px]:grid-cols-2">
          <section className={`overflow-hidden ${card}`}>
            <div className="flex items-center gap-2 px-4 py-3">
              <h2 className="m-0 flex-1 text-[15px] font-semibold">אוטומציות</h2>
              <Link href="/admin/marketing/automations" className="text-[13px] font-semibold text-[#1a1a1a]">לכל האוטומציות</Link>
            </div>
            <div className="grid h-[30px] grid-cols-[minmax(0,1fr)_70px_70px_90px] items-center gap-2 bg-[#f7f7f7] px-4 text-xs font-semibold text-[#4a4a4a]"><span>שם</span><span>מצב</span><span className="text-left">נשלחו</span><span className="text-left">הכנסות</span></div>
            {topFlows.length ? topFlows.map((flow) => (
              <Link key={flow.id} href={`/admin/marketing/automations/${flow.id}`} className="grid grid-cols-[minmax(0,1fr)_70px_70px_90px] items-center gap-2 border-t border-[#f1f1f1] px-4 py-2.5 text-sm text-inherit no-underline hover:bg-[#f7f7f7]">
                <span className="min-w-0"><b className="block truncate">{flow.name}</b><span className="block truncate text-xs text-[#616161]">{triggerTitle(flow.trigger, flow.lookback)}</span></span>
                <span className="inline-flex h-5 w-fit items-center rounded-md px-[7px] text-xs font-semibold" style={flow.on ? { background: "#e3f1df", color: "#0c5132" } : { background: "#ebebeb", color: "#303030" }}>{flow.on ? "פעילה" : "כבויה"}</span>
                <span className="text-left">{formatInteger(flowStats(flow.id)?.sent ?? 0)}</span>
                <b className="text-left" dir="ltr">{formatMoney0(flowStats(flow.id)?.revenue ?? 0)}</b>
              </Link>
            )) : (
              <div className="flex flex-col items-start gap-2 border-t border-[#f1f1f1] px-4 py-5 text-sm text-[#4a4a4a]">
                <span>עוד אין אוטומציות. כדאי להתחיל בעגלה נטושה ובברוכים הבאים.</span>
                <Link href="/admin/marketing/automations" className={darkButton}>לאוטומציות המוכנות</Link>
              </div>
            )}
          </section>

          <section className={`overflow-hidden ${card}`}>
            <div className="flex items-center gap-2 px-4 py-3">
              <h2 className="m-0 flex-1 text-[15px] font-semibold">קמפיינים אחרונים</h2>
              <Link href="/admin/marketing/campaigns" className="text-[13px] font-semibold text-[#1a1a1a]">לכל הקמפיינים</Link>
            </div>
            <div className="grid h-[30px] grid-cols-[minmax(0,1fr)_70px_70px_90px] items-center gap-2 bg-[#f7f7f7] px-4 text-xs font-semibold text-[#4a4a4a]"><span>שם</span><span>מצב</span><span className="text-left">נשלחו</span><span className="text-left">הכנסות</span></div>
            {recentCampaigns.length ? recentCampaigns.map((campaign) => {
              const stats = data?.campaignStats.get(campaign.id);
              return (
                <Link key={campaign.id} href={`/admin/marketing/campaigns/${campaign.id}`} className="grid grid-cols-[minmax(0,1fr)_70px_70px_90px] items-center gap-2 border-t border-[#f1f1f1] px-4 py-2.5 text-sm text-inherit no-underline hover:bg-[#f7f7f7]">
                  <span className="min-w-0"><b className="block truncate">{campaign.name || "קמפיין בלי שם"}</b><span className="block text-xs text-[#616161]">{channelName(campaign.channel)}</span></span>
                  <span className="inline-flex h-5 w-fit items-center rounded-md bg-[#ebebeb] px-[7px] text-xs font-semibold">{campaignStatusLabel(campaign.status)}</span>
                  <span className="text-left">{formatInteger(stats?.sent ?? 0)}</span>
                  <b className="text-left" dir="ltr">{formatMoney0(stats?.revenue ?? 0)}</b>
                </Link>
              );
            }) : (
              <div className="flex flex-col items-start gap-2 border-t border-[#f1f1f1] px-4 py-5 text-sm text-[#4a4a4a]">
                <span>{loaded ? "עוד לא נשלח קמפיין. קמפיין הוא הודעה אחת לכל הרשימה או לפלח." : "טוען…"}</span>
                {loaded ? <Link href="/admin/marketing/campaigns" className={darkButton}>קמפיין ראשון</Link> : null}
              </div>
            )}
          </section>
        </div>

        <section className={`flex flex-col gap-2 p-4 ${card}`}>
          <h2 className="m-0 text-[15px] font-semibold">מאיפה הגיעו נרשמים חדשים</h2>
          {overview?.sources.length ? (
            <div className="flex flex-col gap-1.5">
              {overview.sources.map((item) => {
                const most = Math.max(1, ...overview.sources.map((entry) => entry.joined));
                return (
                  <div key={item.source} className="grid grid-cols-[140px_minmax(0,1fr)_60px] items-center gap-3 text-sm">
                    <span className="truncate">{SOURCES[item.source] ?? item.source}</span>
                    <div className="h-2 overflow-hidden rounded-full bg-[#f1f1f1]"><div className="h-full rounded-full bg-[#1a1a1a]" style={{ width: `${(item.joined / most) * 100}%` }} /></div>
                    <b className="text-left">{formatInteger(item.joined)}</b>
                  </div>
                );
              })}
            </div>
          ) : (
            <p className="m-0 text-sm text-[#4a4a4a]">{overview ? "לא הצטרפו מנויים חדשים בתקופה הזו. פופאפ או שאלון באתר הם הדרך הכי מהירה להגדיל את הרשימה." : "טוען…"}</p>
          )}
        </section>
      </div>
      <div className="flex-1" />
    </div>
  );
}
