"use client";

import Link from "next/link";
import { useRouter } from "next/navigation";
import { useEffect, useState, useSyncExternalStore } from "react";
import { sendTestEmail } from "@/app/admin/marketing/automations/actions";
import { darkButton, softButton } from "@/components/admin/orders/chrome";
import { useAdmin } from "@/components/admin/layout/admin-provider";
import { emailDeliveryRpc, loadMailStats, rate, smsDeliveryRpc, type EmailDeliveryStatus, type MailStats, type SmsDeliveryStatus } from "@/data/live/email-delivery";
import { Icon } from "@/components/ui/icon";
import { createFlow, deleteFlow, getMarketingVersion, installRecipe, listFlows, subscribeMarketing, toggleFlow, triggerTitle } from "@/data/mock/marketing-session";
import { listDiscounts } from "@/data/mock/discount-session";
import { brandPalette } from "@/data/mock/settings-session";
import type { StoreMessagingStatus } from "@/data/live/messaging";
import { getStoreIdentity, getStoreIdentityVersion, subscribeStoreIdentity } from "@/data/live/store-identity";
import { formatInteger, formatMoney0 } from "@/lib/formatting/money";
import { RECIPES, type Recipe } from "@/lib/marketing/recipes";

const CHANNEL_LABEL = { email: "דוא״ל", sms: "SMS" } as const;

function RecipeDialog({ recipe, smsOn, onClose }: { recipe: Recipe; smsOn: boolean; onClose: () => void }) {
  const router = useRouter();
  const { toast } = useAdmin();
  const [code, setCode] = useState("");
  const codes = listDiscounts().filter((discount) => discount.method === "code" && discount.code.trim()).map((discount) => discount.code.trim());
  const sample = recipe.build({ color: "#1a1a1a", code: "" });
  const twin = listFlows().find((flow) => {
    const same = flow.trigger === sample.flow.trigger || (sample.flow.trigger === "לא קנה X ימים" && flow.trigger === "לא קנה 30 יום");
    return same && (!sample.flow.lookback || (flow.lookback || 30) === sample.flow.lookback);
  });
  const clean = code.trim().toUpperCase().replace(/[^A-Z0-9_-]/g, "").slice(0, 32);

  function install() {
    const flow = installRecipe(recipe.build({ color: brandPalette()[0] ?? "#1a1a1a", code: clean }));
    toast("האוטומציה נוצרה כבויה. עברו על ההודעות ואז הפעילו");
    router.push(`/admin/marketing/automations/${flow.id}`);
  }

  return (
    <div className="fixed inset-0 z-50 flex items-center justify-center bg-black/45 px-4" onMouseDown={onClose}>
      <div role="dialog" aria-modal="true" aria-label={recipe.name} className="flex max-h-[90vh] w-full max-w-[480px] flex-col gap-3 overflow-auto rounded-2xl bg-white p-5 text-ink shadow-[0_24px_70px_rgba(0,0,0,.28)]" onMouseDown={(event) => event.stopPropagation()}>
        <div>
          <h2 className="m-0 text-base font-bold">{recipe.name}</h2>
          <p className="m-0 mt-1 text-sm text-[#4a4a4a]">{recipe.detail}</p>
        </div>
        <ol className="m-0 flex flex-col gap-2 rounded-xl bg-[#f7f7f7] p-3 ps-8 text-sm leading-5">
          {recipe.outline.map((line) => <li key={line}>{line}</li>)}
        </ol>
        {recipe.usesCode ? (
          <label className="flex flex-col gap-1.5">
            <span className="text-[13px] font-medium">קוד הטבה, אם יש</span>
            <input value={code} onChange={(event) => setCode(event.target.value)} list="recipe-codes" dir="ltr" autoComplete="off" placeholder="למשל WELCOME10" className="h-9 rounded-lg border border-[#c9c9c9] bg-white px-2.5 text-left text-sm outline-none focus:border-[#1a1a1a]" />
            <datalist id="recipe-codes">{codes.map((item) => <option key={item} value={item} />)}</datalist>
            <span className="text-xs text-[#616161]">הקוד נכתב בתוך ההודעות. הוא צריך להיות קיים בדף ההנחות. אפשר להשאיר ריק ולשלוח בלי הטבה.</span>
          </label>
        ) : null}
        <p className="m-0 text-[13px] text-[#4a4a4a]">ההודעות נבנות בצבע המותג עם הלוגו שלכם, ונשמרות בספריית המיילים כך שאפשר לערוך כל מילה. האוטומציה נוצרת כבויה.</p>
        {recipe.channels.includes("sms") && !smsOn ? <p className="m-0 rounded-lg bg-[#fff5ea] px-3 py-2 text-[13px] text-[#5e4200]">ה-SMS ייצא רק אחרי שמחברים את Pulseem באינטגרציות. בינתיים יוצא רק המייל.</p> : null}
        {twin ? <p className="m-0 rounded-lg bg-[#fff5ea] px-3 py-2 text-[13px] text-[#5e4200]">כבר יש לכם אוטומציה עם אותו טריגר: «{twin.name}». אם שתיהן פעילות, הלקוח יקבל את שתיהן.</p> : null}
        <div className="flex justify-end gap-2">
          <button type="button" className={softButton} onClick={onClose}>ביטול</button>
          <button type="button" className={darkButton} onClick={install}>יצירת האוטומציה</button>
        </div>
      </div>
    </div>
  );
}

function SendTestMail({ saved }: { saved: boolean }) {
  const { toast } = useAdmin();
  useSyncExternalStore(subscribeStoreIdentity, getStoreIdentityVersion, getStoreIdentityVersion);
  const store = getStoreIdentity();
  const [recipient, setRecipient] = useState("");
  const [recipientName, setRecipientName] = useState("");
  const [sending, setSending] = useState(false);
  const field = "h-9 w-full rounded-lg border border-[#c9c9c9] bg-white px-2.5 text-sm outline-none focus:border-[#1a1a1a]";

  async function send() {
    if (!store.storeId || sending || !saved) return;
    setSending(true);
    try {
      const result = await sendTestEmail(store.storeId, recipient, recipientName);
      if ("error" in result) {
        toast(result.error);
        return;
      }
      toast("המייל נשלח. בדקו את התיבה, גם בספאם.");
      setRecipient("");
    } finally {
      setSending(false);
    }
  }

  return (
    <section className="flex flex-col gap-3 rounded-[14px] bg-white p-4 shadow-[0_0_0_1px_rgba(0,0,0,.08)]">
      <div>
        <h2 className="m-0 text-[15px] font-semibold">שליחה עכשיו</h2>
        <p className="m-0 mt-1 text-[13px] leading-5 text-[#4a4a4a]">
          שולח מייל בדיקה לכתובת שתכתבו, מיד, בלי לחכות לאוטומציה. הנושא הוא «בדיקת מייל» והשולח הוא כתובת ה-Resend של החנות.
        </p>
      </div>
      <div className="grid gap-3 min-[700px]:grid-cols-[minmax(0,1.4fr)_minmax(0,1fr)_auto] min-[700px]:items-end">
        <label className="flex flex-col gap-1.5">
          <span className="text-[13px] font-medium">אימייל הלקוח</span>
          <input value={recipient} onChange={(event) => setRecipient(event.target.value)} type="email" dir="ltr" autoComplete="off" disabled={!saved || sending} className={`${field} text-left`} />
        </label>
        <label className="flex flex-col gap-1.5">
          <span className="text-[13px] font-medium">שם, אם יש</span>
          <input value={recipientName} onChange={(event) => setRecipientName(event.target.value)} autoComplete="off" disabled={!saved || sending} className={field} />
        </label>
        <button type="button" className={darkButton} disabled={!saved || sending || recipient.trim() === ""} onClick={() => void send()}>
          {sending ? "שולח…" : "שליחה"}
        </button>
      </div>
      {saved ? null : <p className="m-0 text-[13px] text-[#8e1f0b]">קודם מחברים את Resend בדף האינטגרציות.</p>}
    </section>
  );
}

export function AutomationsScreen({ messaging }: { messaging: StoreMessagingStatus }) {
  const router = useRouter();
  const { toast } = useAdmin();
  const [pendingDelete, setPendingDelete] = useState<number | null>(null);
  const [recipe, setRecipe] = useState<Recipe | null>(null);
  const [email, setEmail] = useState<EmailDeliveryStatus | null>(null);
  const [sms, setSms] = useState<SmsDeliveryStatus | null>(null);
  const [stats, setStats] = useState<MailStats | null>(null);
  useSyncExternalStore(subscribeMarketing, getMarketingVersion, () => 0);
  useSyncExternalStore(subscribeStoreIdentity, getStoreIdentityVersion, getStoreIdentityVersion);
  const storeId = getStoreIdentity().storeId;
  useEffect(() => {
    if (!storeId) return;
    let live = true;
    void loadMailStats(30).then((next) => {
      if (live) setStats(next);
    });
    void emailDeliveryRpc("store_email_status")
      .then((next) => {
        if (live) setEmail(next);
      })
      .catch(() => undefined);
    void smsDeliveryRpc("store_sms_status")
      .then((next) => {
        if (live) setSms(next);
      })
      .catch(() => undefined);
    return () => {
      live = false;
    };
  }, [storeId]);
  const flows = listFlows();
  const statsOf = (id: number) => stats?.flows.find((item) => item.flowId === String(id)) ?? null;
  const emailSaved = email ? email.connected : messaging.email.saved;
  const emailOn = email ? email.connected && email.marketing : messaging.email.saved && messaging.email.marketing;
  const smsOn = sms?.connected === true && sms.keyStatus !== "invalid";

  const recipeCard = (item: Recipe) => (
    <button key={item.key} type="button" className="flex flex-col gap-2 rounded-[14px] border-0 bg-white p-3.5 text-start text-ink shadow-[0_0_0_1px_rgba(0,0,0,.08)] hover:bg-[#f7f7f7]" onClick={() => setRecipe(item)}>
      <span className="flex items-center gap-2"><b className="flex-1">{item.name}</b>{flows.some((flow) => flow.name === item.name) ? <span className="inline-flex h-5 items-center rounded-md bg-[#e3f1df] px-[7px] text-xs font-semibold text-[#0c5132]">קיימת</span> : null}</span>
      <span className="text-[13px] leading-[18px] text-pretty text-[#4a4a4a]">{item.detail}</span>
      <div className="flex gap-1">{item.channels.map((channel) => <span key={channel} className="inline-flex h-5 items-center rounded-md bg-[#ebebeb] px-[7px] text-xs font-semibold">{CHANNEL_LABEL[channel]}</span>)}</div>
    </button>
  );

  return (
    <div className="flex min-h-full flex-col">
      <div className="mx-auto flex w-full max-w-[1100px] flex-col gap-4 px-5 py-4">
        <div className="flex items-center gap-2">
          <h1 className="m-0 flex-1 text-[15px] font-bold">אוטומציות</h1>
          <button type="button" className={softButton} onClick={() => toast("SMS יוצא בין 09:00 ל-21:00, ולא משישי 14:00 עד מוצאי שבת")}>הגדרות שליחה</button>
          <button type="button" className={darkButton} onClick={() => { const flow = createFlow(); router.push(`/admin/marketing/automations/${flow.id}`); }}>יצירת אוטומציה</button>
        </div>
        <div className="grid overflow-hidden rounded-[14px] bg-white shadow-[0_0_0_1px_rgba(0,0,0,.08)] min-[800px]:grid-cols-4">
          {([
            ["אוטומציות פעילות", String(flows.filter((flow) => flow.on).length), false],
            ["הודעות שנשלחו (30 יום)", stats ? formatInteger(stats.totals.sent) : "—", false],
            ["הכנסות מאוטומציות (30 יום)", stats ? formatMoney0(stats.totals.revenue) : "—", false],
            ["מייל מרקטינג", emailOn ? "מחובר" : emailSaved ? "שמור, כבוי לאוטומציות" : "לא מחובר", true],
          ] as const).map(([label, value, connected]) => (
            <div key={label} className="flex flex-col gap-1 border-e border-[#ebebeb] px-[18px] py-3.5"><span className="text-[13px] text-[#4a4a4a]">{label}</span><b className="text-lg" style={connected ? { color: emailOn ? "#0c5132" : "#8e1f0b" } : undefined}>{value}</b></div>
          ))}
        </div>
        {email && !email.connected ? (
          <div className="flex flex-wrap items-center gap-3 rounded-[14px] bg-[#fff5ea] px-4 py-3 text-sm text-[#5e4200]">
            <span className="flex-1">Resend עוד לא מחובר, ולכן אוטומציות לא שולחות מיילים.</span>
            <Link href="/admin/marketing/integrations" className={darkButton}>חיבור באינטגרציות</Link>
          </div>
        ) : email?.lastError ? (
          <div className="flex flex-wrap items-center gap-3 rounded-[14px] bg-[#fff5ea] px-4 py-3 text-sm text-[#5e4200]">
            <span className="flex-1">{email.lastError}</span>
            <Link href="/admin/marketing/integrations" className={softButton}>לחיבור ב-Resend</Link>
          </div>
        ) : null}
        <p className="m-0 text-sm text-[#4a4a4a]">
          {smsOn ? <>SMS: מחובר דרך Pulseem{sms?.credits !== null && sms?.credits !== undefined ? `, יתרה ${formatInteger(sms.credits)} הודעות` : ""}.</> : <>SMS: לא מחובר. <Link href="/admin/marketing/integrations" className="font-semibold text-inherit">מחברים את Pulseem באינטגרציות</Link>.</>}
          {messaging.email.login ? " כניסה עם קוד למייל מסומנת לאתר הזה." : ""}
          {messaging.sms.login ? " כניסה עם קוד ב-SMS מסומנת לאתר הזה." : ""}
          {" "}פתיחות נספרות לפי מה שתיבת הדואר מדווחת, ואייפון מדווח פתיחה גם בלי שהלקוח קרא. הקלקות והכנסות הן המדד המדויק.
        </p>
        <SendTestMail saved={emailSaved} />
        <h2 className="m-0 mt-1.5 text-[15px] font-semibold">האוטומציות שלכם</h2>
        <div className="overflow-hidden rounded-[14px] bg-white shadow-[0_0_0_1px_rgba(0,0,0,.08)]">
          <div className="grid h-[34px] grid-cols-[minmax(0,1fr)_110px_90px_90px_90px_110px_86px] items-center gap-2.5 bg-[#f7f7f7] px-4 text-[13px] font-semibold text-[#4a4a4a]"><span>שם</span><span>ערוץ</span><span className="text-left">נשלחו</span><span className="text-left">פתיחה</span><span className="text-left">הקלקה</span><span className="text-left">הכנסות</span><span>פעיל</span></div>
          {flows.length === 0 ? <div className="border-t border-[#f1f1f1] px-4 py-6 text-sm text-[#4a4a4a]">אין אוטומציות. אפשר ליצור אחת או להתחיל מתבנית.</div> : null}
          {flows.map((flow) => {
            const channels = [...new Set(flow.steps.filter((step) => step.type === "email" || step.type === "sms").map((step) => step.type))];
            return (
              <div key={flow.id} className="grid cursor-pointer grid-cols-[minmax(0,1fr)_110px_90px_90px_90px_110px_86px] items-center gap-2.5 border-t border-[#f1f1f1] px-4 py-2.5 hover:bg-[#f7f7f7]" onClick={() => router.push(`/admin/marketing/automations/${flow.id}`)}>
                <div><b className="block">{flow.name}</b><span className="text-xs text-ink-secondary">טריגר: {triggerTitle(flow.trigger, flow.lookback)}</span></div>
                <div className="flex gap-1">{channels.map((channel) => <span key={channel} className="inline-flex h-5 items-center rounded-md px-[7px] text-xs font-semibold" style={{ background: channel === "email" ? "#e0f0ff" : "#ede7fb", color: channel === "email" ? "#00527c" : "#5b3fc4" }}>{channel === "email" ? "דוא״ל" : "SMS"}</span>)}</div>
                <span className="text-left" title={statsOf(flow.id)?.pending ? `${formatInteger(statsOf(flow.id)?.pending ?? 0)} ממתינים לשליחה` : undefined}>{statsOf(flow.id) ? formatInteger(statsOf(flow.id)?.sent ?? 0) : "—"}</span>
                <span dir="ltr" className="text-left">{rate(statsOf(flow.id)?.opened ?? 0, (statsOf(flow.id)?.sent ?? 0) - (statsOf(flow.id)?.smsSent ?? 0))}</span>
                <span dir="ltr" className="text-left">{rate(statsOf(flow.id)?.clicked ?? 0, statsOf(flow.id)?.sent ?? 0)}</span>
                <b dir="ltr" className="text-left">{statsOf(flow.id) ? formatMoney0(statsOf(flow.id)?.revenue ?? 0) : "—"}</b>
                <div className="flex items-center gap-1.5">
                  <button type="button" role="switch" aria-checked={flow.on} aria-label={flow.on ? "השהיית האוטומציה" : "הפעלת האוטומציה"} className="relative h-[18px] w-8 rounded-full border-0" style={{ background: flow.on ? "#303030" : "#d4d4d4" }} onClick={(event) => { event.stopPropagation(); toggleFlow(flow.id); toast(flow.on ? "האוטומציה הושהתה" : "האוטומציה הופעלה"); }}><span className="absolute top-0.5 size-3.5 rounded-full bg-white" style={{ left: flow.on ? 16 : 2 }} /></button>
                  <button type="button" aria-label={`מחיקת ${flow.name}`} className="grid size-7 place-items-center rounded-lg border-0 bg-transparent text-[#8a8a8a] hover:bg-[#f1f1f1] hover:text-[#8e1f0b]" onClick={(event) => { event.stopPropagation(); setPendingDelete(flow.id); }}>
                    <Icon name="trash" size={16} />
                  </button>
                </div>
              </div>
            );
          })}
        </div>
        <div>
          <h2 className="m-0 mt-2.5 text-[15px] font-semibold">אוטומציות מוכנות</h2>
          <p className="m-0 mt-1 text-[13px] text-[#4a4a4a]">לחיצה אחת בונה את כל המסלול, כולל המיילים וה-SMS בצבעי המותג. אחר כך רק עוברים, מתקנים ומפעילים.</p>
        </div>
        <div className="grid gap-3 min-[800px]:grid-cols-3">
          {RECIPES.filter((item) => !item.baby).map(recipeCard)}
          <button type="button" className="flex flex-col gap-2 rounded-[14px] border border-dashed border-[#c9c9c9] bg-transparent p-3.5 text-start text-ink hover:bg-white" onClick={() => { const flow = createFlow(); router.push(`/admin/marketing/automations/${flow.id}`); }}>
            <b>אוטומציה ריקה</b>
            <span className="text-[13px] leading-[18px] text-pretty text-[#4a4a4a]">בוחרים טריגר ובונים את השלבים לבד.</span>
          </button>
        </div>
        <div>
          <h3 className="m-0 mt-1 text-sm font-semibold">לחנויות של הריון ולידה</h3>
          <p className="m-0 mt-1 text-[13px] text-[#4a4a4a]">מתחילות לפי שבוע ההריון או תאריך הלידה שהלקוחה מסרה בקופה או בשאלון.</p>
        </div>
        <div className="grid gap-3 min-[800px]:grid-cols-3">
          {RECIPES.filter((item) => item.baby).map(recipeCard)}
        </div>
        <p className="m-0 text-[13px] text-[#4a4a4a]">הודעה אחת לכל הרשימה, כמו מבצע או השקה, שולחים מ<Link href="/admin/marketing/campaigns" className="font-semibold text-inherit">קמפיינים</Link>.</p>
      </div>
      <div className="flex-1" />
      {recipe ? <RecipeDialog recipe={recipe} smsOn={smsOn} onClose={() => setRecipe(null)} /> : null}
      {pendingDelete != null ? (
        <div className="fixed inset-0 z-50 flex items-center justify-center bg-black/45 px-4" onMouseDown={() => setPendingDelete(null)}>
          <div role="dialog" aria-modal="true" aria-label="מחיקת אוטומציה" className="w-full max-w-[420px] rounded-2xl bg-white p-5 text-ink shadow-[0_24px_70px_rgba(0,0,0,.28)]" onMouseDown={(event) => event.stopPropagation()}>
            <h2 className="m-0 text-base font-bold">למחוק את {flows.find((flow) => flow.id === pendingDelete)?.name || "האוטומציה"}?</h2>
            <p className="m-0 mt-2 text-sm text-[#4a4a4a]">האוטומציה תוסר מהרשימה. אי אפשר לשחזר אותה.</p>
            <div className="mt-4 flex justify-end gap-2">
              <button type="button" className={softButton} onClick={() => setPendingDelete(null)}>ביטול</button>
              <button type="button" className="h-8 rounded-lg border-0 bg-[#8e1f0b] px-3 text-sm font-semibold text-white" onClick={() => { deleteFlow(pendingDelete); setPendingDelete(null); toast("האוטומציה נמחקה"); }}>מחיקה</button>
            </div>
          </div>
        </div>
      ) : null}
    </div>
  );
}
