"use client";

import { useEffect, useState, useSyncExternalStore } from "react";
import { darkButton, softButton } from "@/components/admin/orders/chrome";
import { useAdmin } from "@/components/admin/layout/admin-provider";
import { smsDeliveryRpc, type SmsDeliveryStatus } from "@/data/live/email-delivery";
import { getStoreIdentity, getStoreIdentityVersion, subscribeStoreIdentity } from "@/data/live/store-identity";
import { formatInteger } from "@/lib/formatting/money";

const field = "h-9 w-full rounded-lg border border-[#c9c9c9] bg-white px-2.5 text-sm outline-none focus:border-[#1a1a1a]";

function Check({ ok, label, detail }: { ok: boolean; label: string; detail?: string }) {
  return (
    <li className="flex items-start gap-2 text-[13px] leading-5">
      <span aria-hidden className="mt-0.5 grid size-4 shrink-0 place-items-center rounded-full text-[10px] font-bold text-white" style={{ background: ok ? "#0c5132" : "#b98900" }}>{ok ? "✓" : "!"}</span>
      <span><b className="font-semibold">{label}</b>{detail ? <span className="text-[#4a4a4a]"> · {detail}</span> : null}</span>
    </li>
  );
}

export function SmsConnectionCard() {
  const { toast } = useAdmin();
  useSyncExternalStore(subscribeStoreIdentity, getStoreIdentityVersion, getStoreIdentityVersion);
  const storeId = getStoreIdentity().storeId;
  const [status, setStatus] = useState<SmsDeliveryStatus | null>(null);
  const [editing, setEditing] = useState(false);
  const [apiKey, setApiKey] = useState("");
  const [sender, setSender] = useState("");
  const [busy, setBusy] = useState<"" | "save" | "check" | "disconnect">("");

  useEffect(() => {
    if (!storeId) return;
    let live = true;
    void smsDeliveryRpc("store_sms_status")
      .then((next) => {
        if (live) setStatus(next);
      })
      .catch(() => undefined);
    return () => {
      live = false;
    };
  }, [storeId]);

  async function run(kind: "save" | "check" | "disconnect") {
    if (busy) return;
    setBusy(kind);
    try {
      if (kind === "save") {
        const next = await smsDeliveryRpc("connect_store_sms", { api_key: apiKey.trim(), sender: sender.trim() });
        setStatus(next);
        setApiKey("");
        setEditing(false);
        toast(next.lastError ? "נשמר. יש עוד דבר אחד לסדר ב-Pulseem" : "ה-SMS מחובר");
      } else if (kind === "check") {
        setStatus(await smsDeliveryRpc("refresh_store_sms"));
        toast("החיבור נבדק");
      } else {
        setStatus(await smsDeliveryRpc("disconnect_store_sms"));
        setEditing(false);
        toast("Pulseem נותק מהחנות");
      }
    } catch (problem) {
      toast(problem instanceof Error ? problem.message : "הפעולה נכשלה");
    } finally {
      setBusy("");
    }
  }

  function startEdit() {
    setSender(status?.sender ?? "");
    setApiKey("");
    setEditing(true);
  }

  const connected = status?.connected === true;
  const keyOk = status?.keyStatus === "ok";
  const credits = status?.credits ?? null;

  return (
    <section className="flex flex-col gap-3 rounded-[14px] bg-white p-4 shadow-[0_0_0_1px_rgba(0,0,0,.08)]">
      <div className="flex items-start gap-3">
        <div className="flex-1">
          <h2 className="m-0 text-[15px] font-semibold">שליחת SMS · Pulseem</h2>
          <p className="m-0 mt-1 text-[13px] leading-5 text-[#4a4a4a]">
            {connected ? (
              <>
                נשלח בשם <bdi dir="ltr">{status?.sender}</bdi> · מפתח שמסתיים ב־<bdi dir="ltr">{status?.hint}</bdi>
              </>
            ) : (
              "מחברים את חשבון ה-Pulseem של החנות, ומשם נשלחים ה-SMS של האוטומציות והקמפיינים."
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
          <Check ok={keyOk} label="מפתח API" detail={keyOk ? "תקין" : status.keyStatus === "invalid" ? "Pulseem דחה את המפתח" : "עוד לא נבדק"} />
          <Check ok={credits !== null && credits > 0} label="יתרת SMS" detail={credits === null ? "עוד לא ידוע" : `${formatInteger(credits)} הודעות`} />
          <Check ok label="קישור הסרה" detail="נוסף לסוף כל SMS שיווקי" />
          <Check ok label="שעות שליחה" detail="09:00–21:00, לא בשבת. הודעה שנופלת מחוץ לשעות ממתינה לבוקר" />
          <Check ok label="מדידה" detail="מסירה מ-Pulseem, והקלקות דרך קישור מקוצר" />
        </ul>
      ) : null}
      {connected && !editing && status?.lastError ? <p className="m-0 rounded-lg bg-[#fff5ea] px-3 py-2 text-[13px] leading-5 text-[#5e4200]">{status.lastError}</p> : null}

      {!connected || editing ? (
        <div className="flex flex-col gap-3">
          <div className="grid gap-3 min-[700px]:grid-cols-2">
            <label className="flex flex-col gap-1.5">
              <span className="text-[13px] font-medium">מפתח API</span>
              <input value={apiKey} onChange={(event) => setApiKey(event.target.value)} type="password" dir="ltr" autoComplete="new-password" spellCheck={false} placeholder={status?.hint ? `שמור · ••••${status.hint}` : ""} className={`${field} text-left`} />
            </label>
            <label className="flex flex-col gap-1.5">
              <span className="text-[13px] font-medium">שם השולח</span>
              <input value={sender} onChange={(event) => setSender(event.target.value)} dir="ltr" autoComplete="off" spellCheck={false} maxLength={11} placeholder="OliSafe" className={`${field} text-left`} />
            </label>
          </div>
          <p className="m-0 text-[13px] leading-5 text-[#4a4a4a]">
            את מפתח ה-API מעתיקים מהגדרות החשבון ב-Pulseem. שם השולח הוא מה שהלקוחה רואה במקום מספר: 3 עד 11 אותיות באנגלית או ספרות, וצריך להיות מאושר בחשבון ה-Pulseem.
          </p>
          <div className="flex flex-wrap justify-end gap-2">
            {connected ? <button type="button" className="h-8 rounded-lg border-0 bg-white px-3 text-sm font-semibold text-[#8e1f0b] shadow-[0_0_0_1px_#d4d4d4]" disabled={busy !== ""} onClick={() => void run("disconnect")}>{busy === "disconnect" ? "מנתקים…" : "ניתוק"}</button> : null}
            {editing ? <button type="button" className={softButton} disabled={busy !== ""} onClick={() => setEditing(false)}>ביטול</button> : null}
            <button type="button" className={darkButton} disabled={busy !== "" || !sender.trim() || (!connected && !apiKey.trim())} onClick={() => void run("save")}>{busy === "save" ? "מחברים…" : connected ? "שמירה" : "חיבור"}</button>
          </div>
        </div>
      ) : null}
    </section>
  );
}
