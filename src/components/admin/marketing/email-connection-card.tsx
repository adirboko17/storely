"use client";

import { useEffect, useState, useSyncExternalStore } from "react";
import { darkButton, softButton } from "@/components/admin/orders/chrome";
import { useAdmin } from "@/components/admin/layout/admin-provider";
import { emailDeliveryRpc, type EmailDeliveryStatus } from "@/data/live/email-delivery";
import { getStoreIdentity, getStoreIdentityVersion, subscribeStoreIdentity } from "@/data/live/store-identity";

const field = "h-9 w-full rounded-lg border border-[#c9c9c9] bg-white px-2.5 text-sm outline-none focus:border-[#1a1a1a]";

function Check({ ok, label, detail }: { ok: boolean; label: string; detail?: string }) {
  return (
    <li className="flex items-start gap-2 text-[13px] leading-5">
      <span aria-hidden className="mt-0.5 grid size-4 shrink-0 place-items-center rounded-full text-[10px] font-bold text-white" style={{ background: ok ? "#0c5132" : "#b98900" }}>{ok ? "✓" : "!"}</span>
      <span><b className="font-semibold">{label}</b>{detail ? <span className="text-[#4a4a4a]"> · {detail}</span> : null}</span>
    </li>
  );
}

export function EmailConnectionCard({ onChange }: { onChange?: (status: EmailDeliveryStatus) => void }) {
  const { toast } = useAdmin();
  useSyncExternalStore(subscribeStoreIdentity, getStoreIdentityVersion, getStoreIdentityVersion);
  const storeId = getStoreIdentity().storeId;
  const [status, setStatus] = useState<EmailDeliveryStatus | null>(null);
  const [editing, setEditing] = useState(false);
  const [apiKey, setApiKey] = useState("");
  const [fromEmail, setFromEmail] = useState("");
  const [fromName, setFromName] = useState("");
  const [busy, setBusy] = useState<"" | "save" | "check" | "disconnect">("");

  useEffect(() => {
    if (!storeId) return;
    let live = true;
    void emailDeliveryRpc("store_email_status")
      .then((next) => {
        if (!live) return;
        setStatus(next);
        onChange?.(next);
      })
      .catch(() => undefined);
    return () => {
      live = false;
    };
  }, [storeId, onChange]);

  function apply(next: EmailDeliveryStatus) {
    setStatus(next);
    onChange?.(next);
  }

  async function run(kind: "save" | "check" | "disconnect") {
    if (busy) return;
    setBusy(kind);
    try {
      if (kind === "save") {
        const next = await emailDeliveryRpc("connect_store_email", { api_key: apiKey.trim(), from_email: fromEmail.trim(), from_name: fromName.trim() });
        apply(next);
        setApiKey("");
        setEditing(false);
        toast(next.lastError ? "נשמר. יש עוד דבר אחד לסדר ב-Resend" : "המייל מחובר");
      } else if (kind === "check") {
        apply(await emailDeliveryRpc("refresh_store_email"));
        toast("החיבור נבדק");
      } else {
        apply(await emailDeliveryRpc("disconnect_store_email"));
        setEditing(false);
        toast("Resend נותק מהחנות");
      }
    } catch (problem) {
      toast(problem instanceof Error ? problem.message : "הפעולה נכשלה");
    } finally {
      setBusy("");
    }
  }

  function startEdit() {
    setFromEmail(status?.fromEmail ?? "");
    setFromName(status?.fromName ?? "");
    setApiKey("");
    setEditing(true);
  }

  const connected = status?.connected === true;
  const domainOk = status?.domainStatus === "verified";
  const fullKey = status?.keyScope === "full";
  const trackingHost = status?.trackingRecord
    ? (status.trackingRecord.includes(".") ? status.trackingRecord : `${status.trackingRecord}.${status.domain || status.fromEmail.split("@")[1] || ""}`)
    : "";

  return (
    <section className="flex flex-col gap-3 rounded-[14px] bg-white p-4 shadow-[0_0_0_1px_rgba(0,0,0,.08)]">
      <div className="flex items-start gap-3">
        <div className="flex-1">
          <h2 className="m-0 text-[15px] font-semibold">שליחת מיילים · Resend</h2>
          <p className="m-0 mt-1 text-[13px] leading-5 text-[#4a4a4a]">
            {connected ? (
              <>
                נשלח מ־<bdi dir="ltr">{status?.fromName ? `${status.fromName} <${status.fromEmail}>` : status?.fromEmail}</bdi> · מפתח שמסתיים ב־<bdi dir="ltr">{status?.hint}</bdi>
              </>
            ) : (
              "מחברים פעם אחת את חשבון ה-Resend של החנות, ומשם כל האוטומציות והקמפיינים נשלחים ממנו."
            )}
          </p>
        </div>
        {connected && !editing ? (
          <div className="flex gap-2">
            <button type="button" className={softButton} disabled={busy !== ""} onClick={() => void run("check")}>{busy === "check" ? "בודקים…" : "בדיקה"}</button>
            <button type="button" className={softButton} disabled={busy !== ""} onClick={startEdit}>עריכה</button>
          </div>
        ) : null}
      </div>

      {connected && !editing && status ? (
        <ul className="m-0 flex list-none flex-col gap-1.5 p-0">
          <Check ok={fullKey} label="מפתח API" detail={fullKey ? "Full access" : status.keyScope === "sending" ? "מוגבל לשליחה בלבד" : status.keyScope === "invalid" ? "Resend דחה את המפתח" : "עוד לא נבדק"} />
          <Check ok={domainOk} label={`דומיין ${status.domain || status.fromEmail.split("@")[1] || ""}`} detail={domainOk ? "מאומת" : status.domainStatus === "unknown" ? "עוד לא נבדק" : "לא מאומת"} />
          <Check ok={status.tracking} label="מדידת פתיחות והקלקות" detail={status.tracking ? "פעילה" : status.trackingRecord ? "ממתינה לרשומת DNS" : "כבויה"} />
          <Check ok={status.webhook} label="דיווח אירועים מ-Resend" detail={status.webhook ? "מחובר" : "לא מחובר"} />
          <Check ok label="קישור הסרה מרשימת התפוצה" detail="נוסף לכל מייל שיווקי" />
        </ul>
      ) : null}
      {connected && !editing && status && !status.tracking && status.trackingRecord ? (
        <div className="rounded-lg bg-[#fff5ea] px-3 py-2 text-[13px] leading-5 text-[#5e4200]">
          <p className="m-0">כדי שהקמפיינים יראו פתיחות והקלקות, מוסיפים אצל ספק הדומיין רשומת CNAME ואז לוחצים בדיקה.</p>
          <p className="m-0 mt-1" dir="ltr">
            <b>{trackingHost}</b>
            {" → "}
            <b>{status.trackingValue}</b>
          </p>
        </div>
      ) : null}
      {connected && !editing && status?.lastError && (status.tracking || !status.trackingRecord) ? <p className="m-0 rounded-lg bg-[#fff5ea] px-3 py-2 text-[13px] leading-5 text-[#5e4200]">{status.lastError}</p> : null}

      {!connected || editing ? (
        <div className="flex flex-col gap-3">
          <div className="grid gap-3 min-[700px]:grid-cols-3">
            <label className="flex flex-col gap-1.5">
              <span className="text-[13px] font-medium">מפתח API</span>
              <input value={apiKey} onChange={(event) => setApiKey(event.target.value)} type="password" dir="ltr" autoComplete="new-password" placeholder={status?.hint ? `שמור · ••••${status.hint}` : "re_..."} className={`${field} text-left`} />
            </label>
            <label className="flex flex-col gap-1.5">
              <span className="text-[13px] font-medium">כתובת השולח</span>
              <input value={fromEmail} onChange={(event) => setFromEmail(event.target.value)} type="email" dir="ltr" autoComplete="off" placeholder="hello@yourstore.com" className={`${field} text-left`} />
            </label>
            <label className="flex flex-col gap-1.5">
              <span className="text-[13px] font-medium">שם השולח</span>
              <input value={fromName} onChange={(event) => setFromName(event.target.value)} autoComplete="off" placeholder="שם החנות" className={field} />
            </label>
          </div>
          <p className="m-0 text-[13px] leading-5 text-[#4a4a4a]">
            ב-Resend: מוסיפים את הדומיין של החנות ומאמתים אותו, ואז יוצרים API key עם הרשאת Full access. עם הרשאה כזו Storely מפעיל את מדידת הפתיחות וההקלקות, ואם חסרה רשומת DNS היא תופיע כאן.
          </p>
          <div className="flex flex-wrap justify-end gap-2">
            {connected ? <button type="button" className="h-8 rounded-lg border-0 bg-white px-3 text-sm font-semibold text-[#8e1f0b] shadow-[0_0_0_1px_#d4d4d4]" disabled={busy !== ""} onClick={() => void run("disconnect")}>{busy === "disconnect" ? "מנתקים…" : "ניתוק"}</button> : null}
            {editing ? <button type="button" className={softButton} disabled={busy !== ""} onClick={() => setEditing(false)}>ביטול</button> : null}
            <button type="button" className={darkButton} disabled={busy !== "" || !fromEmail.trim() || (!connected && !apiKey.trim())} onClick={() => void run("save")}>{busy === "save" ? "מחברים…" : connected ? "שמירה" : "חיבור"}</button>
          </div>
        </div>
      ) : null}
    </section>
  );
}
