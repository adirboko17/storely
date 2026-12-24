"use client";

import Link from "next/link";
import { useCallback, useEffect, useState, useSyncExternalStore, type ReactNode } from "react";
import { darkButton, softButton } from "@/components/admin/orders/chrome";
import { useAdmin } from "@/components/admin/layout/admin-provider";
import { EmailHtmlPreview } from "@/components/admin/marketing/email-html-preview";
import { rate } from "@/data/live/email-delivery";
import { getStoreIdentity } from "@/data/live/store-identity";
import { getEmail, getMarketingVersion, getSms, listEmails, listSms, subscribeMarketing } from "@/data/mock/marketing-session";
import { getSettings, getSettingsVersion, subscribeSettings } from "@/data/mock/settings-session";
import { formatInteger, formatMoney0 } from "@/lib/formatting/money";
import {
  audienceLabel,
  blockReasonLabel,
  campaignStatusLabel,
  channelName,
  duplicateCampaign,
  listCampaigns,
  loadAudience,
  loadAudienceSummary,
  loadCampaignStats,
  saveCampaign,
  scheduleCampaign,
  sendCampaignTest,
  unscheduleCampaign,
  type AudienceKey,
  type AudienceMember,
  type AudienceSummary,
  type CampaignChannel,
  type CampaignStats,
  type MarketingCampaign,
} from "@/lib/marketing/campaigns";
import { customerSegmentDetail, listCustomerSegments, type CustomerSegment } from "@/lib/marketing/customer-segments";

const field = "mt-1 h-[34px] w-full rounded-[10px] border border-[#c9c9c9] bg-white px-3 font-normal";

const AUDIENCE_HELP: Record<AudienceKey, string> = {
  subscribed: "כל מי שאישר לקבל דיוור בערוץ הזה.",
  all: "כל הלקוחות. בפועל נשלח רק למי שאישר לקבל דיוור.",
  fresh: "לקוחות שנוספו לחנות בימים שתבחרו.",
  repeat: "לקוחות שרכשו יותר מפעמיים.",
};

function localValue(iso: string | null) {
  if (!iso) return "";
  const date = new Date(iso);
  if (Number.isNaN(date.getTime())) return "";
  const pad = (value: number) => String(value).padStart(2, "0");
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}T${pad(date.getHours())}:${pad(date.getMinutes())}`;
}

function whenLabel(iso: string | null) {
  if (!iso) return "";
  return new Date(iso).toLocaleString("he-IL", { weekday: "long", day: "numeric", month: "long", hour: "2-digit", minute: "2-digit" });
}

function Step({ n, title, detail, children }: { n: number; title: string; detail: string; children: ReactNode }) {
  return (
    <section className="grid grid-cols-[28px_minmax(0,1fr)] gap-3">
      <span className="grid size-7 place-items-center rounded-full bg-[#f1f1f1] text-[13px] font-semibold">{n}</span>
      <div className="min-w-0">
        <h2 className="m-0 text-sm font-semibold">{title}</h2>
        <p className="m-0 mt-0.5 text-[13px] leading-5 text-[#4a4a4a]">{detail}</p>
        <div className="mt-2">{children}</div>
      </div>
    </section>
  );
}

function Metric({ label, value, sub }: { label: string; value: string; sub?: string }) {
  return (
    <div className="rounded-[10px] bg-[#f7f7f7] px-3 py-2">
      <span className="block text-[12px] text-[#4a4a4a]">{label}</span>
      <b className="block text-lg">{value}</b>
      {sub ? <span className="text-[12px] text-[#4a4a4a]">{sub}</span> : null}
    </div>
  );
}

function Results({ campaign, stats }: { campaign: MarketingCampaign; stats: CampaignStats | null }) {
  const sent = stats?.sent ?? 0;
  const sms = campaign.channel === "sms";
  return (
    <section className="grid gap-3 rounded-[14px] bg-white p-4 shadow-[0_0_0_1px_rgba(0,0,0,.08)]">
      <div>
        <h2 className="m-0 text-sm font-semibold">תוצאות</h2>
        <p className="m-0 mt-0.5 text-[13px] text-[#4a4a4a]">
          {campaign.status === "sending" ? `בשליחה עכשיו · ${formatInteger(stats?.pending ?? 0)} עוד בתור` : `נשלח ל-${formatInteger(sent)} לקוחות`}
        </p>
      </div>
      <div className="grid grid-cols-2 gap-2 min-[700px]:grid-cols-4">
        <Metric label="נשלחו" value={formatInteger(sent)} sub={stats?.failed ? `${formatInteger(stats.failed)} נכשלו` : undefined} />
        {sms ? (
          <Metric label="נמסרו" value={rate(stats?.delivered ?? 0, sent)} sub={formatInteger(stats?.delivered ?? 0)} />
        ) : (
          <Metric label="פתיחות" value={rate(stats?.opened ?? 0, sent)} sub={formatInteger(stats?.opened ?? 0)} />
        )}
        <Metric label="הקלקות" value={rate(stats?.clicked ?? 0, sent)} sub={formatInteger(stats?.clicked ?? 0)} />
        <Metric label="הכנסות" value={formatMoney0(stats?.revenue ?? 0)} sub={`${formatInteger(stats?.orders ?? 0)} הזמנות`} />
      </div>
      {stats?.unsubscribed ? <p className="m-0 text-[13px] text-[#4a4a4a]">{formatInteger(stats.unsubscribed)} הסירו את עצמם מהדיוור.</p> : null}
      {stats?.lastFailure ? <p className="m-0 rounded-lg bg-[#fdf4f2] px-3 py-2 text-[13px] text-[#8e1f0b]">שגיאה אחרונה בשליחה: {stats.lastFailure === "invalid" ? "כתובת מייל לא תקינה" : stats.lastFailure}</p> : null}
    </section>
  );
}

export function CampaignEditorScreen({ campaignId }: { campaignId: string }) {
  const { toast } = useAdmin();
  useSyncExternalStore(subscribeMarketing, getMarketingVersion, () => 0);
  useSyncExternalStore(subscribeSettings, getSettingsVersion, () => 0);
  const emails = listEmails();
  const messages = listSms();
  const [campaign, setCampaign] = useState<MarketingCampaign | null>(null);
  const [missing, setMissing] = useState(false);
  const [timing, setTiming] = useState<"now" | "later">("now");
  const [when, setWhen] = useState("");
  const [audience, setAudience] = useState<AudienceMember[] | null>(null);
  const [summary, setSummary] = useState<AudienceSummary | null>(null);
  const [audienceState, setAudienceState] = useState<"loading" | "ready" | "error">("loading");
  const [query, setQuery] = useState("");
  const [showBlocked, setShowBlocked] = useState(false);
  const [segments, setSegments] = useState<CustomerSegment[]>([]);
  const [stats, setStats] = useState<CampaignStats | null>(null);
  const [testAddress, setTestAddress] = useState("");
  const [confirming, setConfirming] = useState(false);
  const [busy, setBusy] = useState<"" | "save" | "test" | "send" | "unschedule">("");

  const reload = useCallback(async () => {
    const [rows, allStats] = await Promise.all([listCampaigns(), loadCampaignStats()]);
    const found = rows.find((row) => row.id === campaignId) ?? null;
    setCampaign(found);
    setMissing(!found);
    setStats(allStats.get(campaignId) ?? null);
    return found;
  }, [campaignId]);

  useEffect(() => {
    let alive = true;
    Promise.all([listCampaigns(), loadCampaignStats()]).then(([rows, allStats]) => {
      if (!alive) return;
      const found = rows.find((row) => row.id === campaignId) ?? null;
      setCampaign(found);
      setMissing(!found);
      setStats(allStats.get(campaignId) ?? null);
      setWhen(localValue(found?.scheduledAt ?? null));
      setTiming(found?.scheduledAt ? "later" : "now");
    }).catch((error: Error) => toast(error.message));
    return () => { alive = false; };
  }, [campaignId, toast]);

  const status = campaign?.status;
  useEffect(() => {
    if (status !== "scheduled" && status !== "sending") return;
    const timer = window.setInterval(() => void reload().catch(() => undefined), 10000);
    return () => window.clearInterval(timer);
  }, [status, reload]);

  useEffect(() => {
    let alive = true;
    listCustomerSegments().then((rows) => { if (alive) setSegments(rows); }).catch((error: Error) => toast(error.message));
    return () => { alive = false; };
  }, [toast]);

  const selectedSegment = segments.find((segment) => segment.id === campaign?.savedSegmentId) ?? null;

  useEffect(() => {
    if (!campaign) return;
    const audienceKey = campaign.audience;
    const days = campaign.lookbackDays;
    const channel = campaign.channel;
    const segment = selectedSegment;
    let alive = true;
    const timer = window.setTimeout(() => {
      setAudienceState("loading");
      Promise.all([loadAudienceSummary(channel, audienceKey, days, segment), loadAudience(audienceKey, days, segment, channel)]).then(([counts, rows]) => {
        if (!alive) return;
        setSummary(counts);
        setAudience(rows);
        setAudienceState("ready");
        setShowBlocked(false);
      }).catch((error: Error) => {
        if (!alive) return;
        setAudience(null);
        setSummary(null);
        setAudienceState("error");
        toast(error.message);
      });
    }, audienceKey === "fresh" ? 400 : 0);
    return () => {
      alive = false;
      window.clearTimeout(timer);
    };
  }, [campaign?.id, campaign?.audience, campaign?.lookbackDays, campaign?.savedSegmentId, campaign?.channel, selectedSegment, toast]);

  if (missing) return <p className="px-5 py-6 text-sm">הקמפיין לא נמצא בחנות הזו.</p>;
  if (!campaign) return <p className="px-5 py-6 text-sm text-[#4a4a4a]">טוען קמפיין…</p>;

  const sms = campaign.channel === "sms";
  const email = !sms && campaign.messageId ? getEmail(campaign.messageId) : null;
  const message = sms && campaign.smsId ? getSms(campaign.smsId) : null;
  const locked = campaign.status !== "draft";
  const rows = audience ?? [];
  const blocked = rows.filter((member) => !member.allowed);
  const allowedCount = summary?.allowed ?? rows.length - blocked.length;
  const blockedCount = summary ? summary.total - summary.allowed : blocked.length;
  const reasonCounts = summary ? Object.entries(summary.reasons) : [];
  const needle = query.trim().toLowerCase();
  const matches = needle
    ? rows.filter((member) => member.name.toLowerCase().includes(needle) || member.email.toLowerCase().includes(needle)).slice(0, 8)
    : [];
  const sendTime = timing === "later" ? new Date(when) : null;
  const contentReady = sms ? Boolean(message?.text.trim()) : Boolean(email);

  async function persist(next: Partial<MarketingCampaign> = {}) {
    const merged = { ...campaign!, ...next };
    const saved = await saveCampaign({
      id: merged.id,
      name: merged.name,
      channel: merged.channel,
      messageId: merged.messageId,
      smsId: merged.smsId,
      audience: merged.audience,
      lookbackDays: merged.lookbackDays,
      savedSegmentId: merged.savedSegmentId,
      status: "draft",
    });
    setCampaign(saved);
    return saved;
  }

  async function act(kind: "save" | "test" | "unschedule", work: () => Promise<string>) {
    if (busy) return;
    setBusy(kind);
    try {
      toast(await work());
    } catch (error) {
      toast(error instanceof Error ? error.message : "הפעולה נכשלה");
    } finally {
      setBusy("");
    }
  }

  function askToSend() {
    if (!contentReady) {
      toast(sms ? "בחרו הודעת SMS עם טקסט" : "בחרו מייל מהספרייה");
      return;
    }
    if (sendTime && (Number.isNaN(sendTime.getTime()) || sendTime.getTime() <= Date.now())) {
      toast("בחרו מועד עתידי");
      return;
    }
    if (!allowedCount) {
      toast("אין בקהל הזה אף לקוח שמותר לשלוח אליו");
      return;
    }
    setConfirming(true);
  }

  async function send() {
    if (busy) return;
    setBusy("send");
    try {
      await persist();
      const result = await scheduleCampaign(campaign!.id, sendTime ? sendTime.toISOString() : null);
      setConfirming(false);
      await reload();
      toast(sendTime ? `הקמפיין תוזמן ל-${whenLabel(result.scheduledAt)}` : "הקמפיין יוצא לדרך. השליחה מתחילה תוך דקה");
    } catch (error) {
      toast(error instanceof Error ? error.message : "לא הצלחנו לשלוח");
    } finally {
      setBusy("");
    }
  }

  const testPlaceholder = sms ? "050-0000000" : "you@example.com";

  return (
    <div className="flex min-h-full flex-col">
      <div className="mx-auto flex w-full max-w-[1100px] flex-col gap-4 px-5 py-4">
        <div className="flex items-start gap-3">
          <div className="min-w-0 flex-1">
            <Link href="/admin/marketing/campaigns" className="text-sm text-[#4a4a4a] no-underline">קמפיינים</Link>
            <input aria-label="שם הקמפיין" value={campaign.name} disabled={locked} onChange={(event) => setCampaign({ ...campaign, name: event.target.value })} className="mt-1 h-10 w-full rounded-[10px] border border-[#c9c9c9] bg-white px-3 text-base font-bold outline-none" />
          </div>
          <span className="mt-7 inline-flex h-6 items-center rounded-md bg-[#ebebeb] px-2 text-xs font-semibold">{channelName(campaign.channel)} · {campaignStatusLabel(campaign.status)}</span>
        </div>
        <p className="m-0 text-sm text-[#4a4a4a]">שליחה אחת לקהל שבחרתם, עכשיו או במועד שתבחרו. נשלח רק למי שאישר לקבל דיוור, וכל הודעה כוללת קישור הסרה.</p>

        {campaign.status === "draft" && campaign.lastError ? (
          <p className="m-0 rounded-[10px] bg-[#fff5ea] px-3 py-2 text-sm text-[#5e4200]">הקמפיין לא יצא: {campaign.lastError}</p>
        ) : null}
        {campaign.status === "scheduled" ? (
          <div className="flex flex-wrap items-center gap-3 rounded-[10px] bg-[#eaf4ff] px-3 py-2 text-sm text-[#00366d]">
            <span className="flex-1">מתוזמן ל-{whenLabel(campaign.scheduledAt)}. כדי לשנות משהו מבטלים קודם את התזמון.</span>
            <button type="button" className={softButton} disabled={busy !== ""} onClick={() => void act("unschedule", async () => {
              await unscheduleCampaign(campaign.id);
              await reload();
              return "התזמון בוטל. הקמפיין חזר לטיוטה";
            })}>{busy === "unschedule" ? "מבטלים…" : "ביטול תזמון"}</button>
          </div>
        ) : null}
        {campaign.status === "sending" || campaign.status === "sent" ? <Results campaign={campaign} stats={stats} /> : null}

        <div className="grid items-start gap-4 min-[900px]:grid-cols-[minmax(0,1fr)_320px]">
          <div className="grid gap-5 rounded-[14px] bg-white p-4 shadow-[0_0_0_1px_rgba(0,0,0,.08)]">
            <Step n={1} title="מה נשלח" detail="בוחרים ערוץ, ואז מייל או SMS מתוך הספרייה במיילים ו-SMS.">
              <div className="mb-2 inline-flex rounded-[10px] bg-[#f1f1f1] p-0.5">
                {(["email", "sms"] as CampaignChannel[]).map((channel) => (
                  <button
                    key={channel}
                    type="button"
                    disabled={locked}
                    aria-pressed={campaign.channel === channel}
                    onClick={() => setCampaign({ ...campaign, channel })}
                    className={`h-7 rounded-lg border-0 px-3 text-[13px] font-semibold ${campaign.channel === channel ? "bg-white shadow-[0_1px_2px_rgba(0,0,0,.12)]" : "bg-transparent text-[#4a4a4a]"}`}
                  >
                    {channelName(channel)}
                  </button>
                ))}
              </div>
              {sms ? (
                <>
                  <label className="block text-sm">
                    הודעת SMS
                    <select className={field} disabled={locked} value={campaign.smsId} onChange={(event) => setCampaign({ ...campaign, smsId: event.target.value })}>
                      <option value="">בחרו הודעה מהספרייה</option>
                      {messages.map((item) => <option key={item.id} value={item.id}>{item.name}</option>)}
                    </select>
                  </label>
                  {message ? <Link href={`/admin/marketing/sms/${message.id}`} className="mt-2 inline-block text-[13px] text-[#4a4a4a]">עריכת ההודעה</Link> : null}
                </>
              ) : (
                <>
                  <label className="block text-sm">
                    מייל
                    <select className={field} disabled={locked} value={campaign.messageId ?? ""} onChange={(event) => setCampaign({ ...campaign, messageId: event.target.value || null })}>
                      <option value="">בחרו מייל מהספרייה</option>
                      {emails.map((item) => <option key={item.id} value={item.id}>{item.name}</option>)}
                    </select>
                  </label>
                  {email ? <Link href={`/admin/marketing/emails/${email.id}`} className="mt-2 inline-block text-[13px] text-[#4a4a4a]">עריכת המייל</Link> : <p className="m-0 mt-2 text-[13px] text-[#4a4a4a]">אחרי הבחירה תופיע למטה תצוגה של המייל.</p>}
                </>
              )}
            </Step>
            <Step n={2} title="למי נשלח" detail={selectedSegment ? customerSegmentDetail(selectedSegment) : AUDIENCE_HELP[campaign.audience]}>
              <label className="text-sm">
                קהל
                <select className={field} disabled={locked} value={campaign.savedSegmentId ? `segment:${campaign.savedSegmentId}` : campaign.audience} onChange={(event) => {
                  const value = event.target.value;
                  if (value.startsWith("segment:")) {
                    const segment = segments.find((item) => item.id === value.slice(8));
                    setCampaign({ ...campaign, savedSegmentId: segment?.id ?? null, savedSegmentName: segment?.name ?? null });
                    return;
                  }
                  setCampaign({ ...campaign, audience: value as AudienceKey, savedSegmentId: null, savedSegmentName: null });
                }}>
                  {(["subscribed", "all", "fresh", "repeat"] as AudienceKey[]).map((key) => <option key={key} value={key}>{audienceLabel(key)}</option>)}
                  {segments.length ? <optgroup label="פלחים שמורים">{segments.map((segment) => <option key={segment.id} value={`segment:${segment.id}`}>{segment.name}</option>)}</optgroup> : null}
                </select>
              </label>
              {campaign.audience === "fresh" && !campaign.savedSegmentId ? (
                <label className="mt-2 block text-sm">
                  כמה ימים אחורה
                  <input className={field} inputMode="numeric" disabled={locked} value={campaign.lookbackDays ?? 30} onChange={(event) => setCampaign({ ...campaign, lookbackDays: Number(event.target.value.replace(/[^\d]/g, "")) || 0 })} />
                </label>
              ) : null}
            </Step>
            <Step n={3} title="מתי נשלח" detail={sms ? "SMS יוצא רק בין 09:00 ל-21:00, ולא משישי 14:00 עד מוצאי שבת. הודעה שנופלת מחוץ לשעות תצא בבוקר." : "עכשיו, או במועד שתבחרו עד שנה קדימה."}>
              <div className="flex flex-col gap-2 text-sm">
                <label className="flex items-center gap-2">
                  <input type="radio" name="timing" disabled={locked} checked={timing === "now"} onChange={() => setTiming("now")} />
                  עכשיו
                </label>
                <label className="flex items-center gap-2">
                  <input type="radio" name="timing" disabled={locked} checked={timing === "later"} onChange={() => setTiming("later")} />
                  במועד מסוים
                </label>
                {timing === "later" ? <input aria-label="מועד שליחה" className={field} type="datetime-local" disabled={locked} value={when} onChange={(event) => setWhen(event.target.value)} /> : null}
              </div>
            </Step>
            <Step n={4} title="בדיקה לפני שליחה" detail={sms ? "שולחים SMS אחד לטלפון שלכם, בדיוק כמו שהלקוחות יקבלו." : "שולחים מייל אחד לכתובת שלכם, עם [בדיקה] בתחילת הנושא."}>
              <div className="flex gap-2">
                <input aria-label="כתובת לבדיקה" className={`${field} mt-0 flex-1`} dir="ltr" value={testAddress} placeholder={testPlaceholder} onChange={(event) => setTestAddress(event.target.value)} />
                <button type="button" className={softButton} disabled={busy !== "" || !testAddress.trim() || !contentReady} onClick={() => void act("test", async () => {
                  if (!locked) await persist();
                  await sendCampaignTest(campaign.id, testAddress.trim());
                  return sms ? "SMS בדיקה נשלח" : "מייל בדיקה נשלח";
                })}>{busy === "test" ? "שולחים…" : "שליחת בדיקה"}</button>
              </div>
            </Step>
            <div className="flex flex-wrap items-center gap-2 border-t border-[#f1f1f1] pt-4">
              {!locked ? (
                <>
                  <button type="button" className={darkButton} disabled={busy !== ""} onClick={askToSend}>{timing === "later" ? "תזמון" : "שליחה עכשיו"}</button>
                  <button type="button" className={softButton} disabled={busy !== ""} onClick={() => void act("save", async () => {
                    await persist();
                    return "הטיוטה נשמרה";
                  })}>{busy === "save" ? "שומרים…" : "שמירת טיוטה"}</button>
                </>
              ) : null}
              <button type="button" className="h-[30px] rounded-[10px] border-0 bg-transparent px-2 text-sm font-semibold text-[#4a4a4a]" onClick={() => void duplicateCampaign(campaign).then(() => toast("נוצר עותק בטיוטה")).catch((error: Error) => toast(error.message))}>שכפול</button>
            </div>
          </div>

          <aside className="grid gap-3 rounded-[14px] bg-white p-4 shadow-[0_0_0_1px_rgba(0,0,0,.08)]">
            <div>
              <h2 className="m-0 text-sm font-semibold">מי יקבל</h2>
              <p className="m-0 mt-0.5 text-[13px] leading-5 text-[#4a4a4a]">{selectedSegment?.name ?? audienceLabel(campaign.audience)} · {channelName(campaign.channel)}</p>
            </div>
            {audienceState === "loading" ? <p className="m-0 text-sm text-[#4a4a4a]">בודקים מי ייכלל בקהל…</p> : null}
            {audienceState === "error" ? <p className="m-0 text-sm text-[#4a4a4a]">לא הצלחנו לטעון את הקהל.</p> : null}
            {audienceState === "ready" ? (
              <>
                <div className="grid grid-cols-2 gap-2">
                  <div className="rounded-[10px] bg-[#f3fbf6] px-3 py-2">
                    <b className="block text-lg" style={{ color: "#0c5132" }}>{formatInteger(allowedCount)}</b>
                    <span className="text-[13px] text-[#4a4a4a]">{sms ? "יקבלו SMS" : "יקבלו את המייל"}</span>
                  </div>
                  <div className="rounded-[10px] bg-[#fdf4f2] px-3 py-2">
                    <b className="block text-lg" style={{ color: blockedCount ? "#8e1f0b" : "#4a4a4a" }}>{formatInteger(blockedCount)}</b>
                    <span className="text-[13px] text-[#4a4a4a]">לא יישלח אליהם</span>
                  </div>
                </div>
                {summary?.total === 0 ? <p className="m-0 text-sm text-[#4a4a4a]">אין לקוחות שמתאימים לקהל הזה.</p> : null}
                {reasonCounts.map(([reason, count]) => (
                  <div key={reason} className="flex items-center justify-between text-sm">
                    <span>{blockReasonLabel(reason)}</span>
                    <b>{formatInteger(count)}</b>
                  </div>
                ))}
                {blocked.length > 0 ? (
                  <button type="button" className="justify-self-start text-[13px] font-semibold text-[#4a4a4a]" onClick={() => setShowBlocked((open) => !open)}>
                    {showBlocked ? "הסתרת השמות" : "הצגת מי שלא יישלח"}
                  </button>
                ) : null}
                {showBlocked ? blocked.slice(0, 30).map((member) => (
                  <div key={member.customerId} className="text-sm">
                    <span className="block">{member.name}</span>
                    <span className="text-[12px] text-[#8e1f0b]"><bdi dir="ltr">{member.email || "—"}</bdi> · {blockReasonLabel(member.reason)}</span>
                  </div>
                )) : null}
                {showBlocked && blocked.length > 30 ? <p className="m-0 text-[13px] text-[#4a4a4a]">מוצגים 30 הראשונים מתוך {formatInteger(blockedCount)}.</p> : null}
                <label className="text-sm">
                  בדיקת לקוח
                  <input className={field} value={query} placeholder={sms ? "שם או טלפון" : "שם או אימייל"} onChange={(event) => setQuery(event.target.value)} />
                </label>
                {needle ? matches.map((member) => (
                  <div key={member.customerId} className="text-sm">
                    <span className="block">{member.name}</span>
                    <span className="text-[12px] font-semibold" style={{ color: member.allowed ? "#0c5132" : "#8e1f0b" }}><bdi dir="ltr">{member.email || "—"}</bdi> · {member.allowed ? "יקבל" : blockReasonLabel(member.reason)}</span>
                  </div>
                )) : null}
                {needle && matches.length === 0 ? <p className="m-0 text-[13px] text-[#4a4a4a]">אין לקוח תואם בקהל שנטען.</p> : null}
              </>
            ) : null}
          </aside>
        </div>

        {email ? <EmailHtmlPreview email={email} storeName={getStoreIdentity().name} logoUrl={getSettings().logo} compact /> : null}
        {message ? (
          <section className="grid gap-2 rounded-[14px] bg-white p-4 shadow-[0_0_0_1px_rgba(0,0,0,.08)]">
            <h2 className="m-0 text-sm font-semibold">כך זה ייראה בטלפון</h2>
            <p className="m-0 max-w-[340px] whitespace-pre-wrap rounded-2xl rounded-bl-md bg-[#f1f1f1] px-3.5 py-2.5 text-sm leading-6">
              {message.text}
              {"\n"}להסרה: <span dir="ltr">ecomstorely.app/s/…</span>
            </p>
            <p className="m-0 text-[12px] text-[#4a4a4a]">קישורים בהודעה מתקצרים אוטומטית כדי למדוד הקלקות, וקישור ההסרה נוסף בסוף.</p>
          </section>
        ) : null}
      </div>

      {confirming ? (
        <div className="fixed inset-0 z-[60] grid place-items-center bg-black/50 p-4" onClick={() => busy === "" && setConfirming(false)}>
          <div role="dialog" aria-modal="true" aria-labelledby="send-title" className="w-full max-w-[440px] rounded-2xl bg-white p-5 shadow-[0_20px_40px_rgba(0,0,0,.25)]" onClick={(event) => event.stopPropagation()}>
            <h2 id="send-title" className="m-0 text-[15px] font-bold">{sendTime ? "לתזמן את הקמפיין?" : "לשלוח עכשיו?"}</h2>
            <p className="m-0 mt-2 text-sm leading-6 text-[#303030]">
              {sms ? "SMS" : "המייל"} יישלח ל-<b>{formatInteger(allowedCount)}</b> לקוחות {sendTime ? <>ב-{whenLabel(sendTime.toISOString())}</> : "תוך דקה"}.
              {sms ? " כל SMS מוריד קרדיט מחשבון ה-Pulseem." : ""} אחרי שהשליחה מתחילה אי אפשר לעצור אותה.
            </p>
            <div className="mt-4 flex justify-end gap-2">
              <button type="button" className={softButton} disabled={busy !== ""} onClick={() => setConfirming(false)}>ביטול</button>
              <button type="button" className={darkButton} disabled={busy !== ""} onClick={() => void send()}>{busy === "send" ? "שולחים…" : sendTime ? "תזמון" : "שליחה"}</button>
            </div>
          </div>
        </div>
      ) : null}
    </div>
  );
}
