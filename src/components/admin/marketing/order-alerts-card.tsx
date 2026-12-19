"use client";

import { useEffect, useState, useSyncExternalStore } from "react";
import { darkButton, softButton } from "@/components/admin/orders/chrome";
import { useAdmin } from "@/components/admin/layout/admin-provider";
import { loadOrderAlerts, saveOrderAlerts, sendTestOrderAlert, type OrderAlerts } from "@/data/live/email-delivery";
import { getStoreIdentity, getStoreIdentityVersion, subscribeStoreIdentity } from "@/data/live/store-identity";

const MAX = 5;
const EMAIL_RE = /^[^\s@<>"]+@[^\s@<>"]+\.[^\s@<>"]+$/;
const field = "h-9 min-w-0 flex-1 rounded-lg border border-[#c9c9c9] bg-white px-2.5 text-left text-sm outline-none focus:border-[#1a1a1a]";

export function OrderAlertsCard() {
  const { toast } = useAdmin();
  useSyncExternalStore(subscribeStoreIdentity, getStoreIdentityVersion, getStoreIdentityVersion);
  const storeId = getStoreIdentity().storeId;
  const [alerts, setAlerts] = useState<OrderAlerts | null>(null);
  const [draft, setDraft] = useState<string[]>([]);
  const [adding, setAdding] = useState("");
  const [busy, setBusy] = useState<"" | "save" | "test">("");

  useEffect(() => {
    if (!storeId) return;
    let live = true;
    void loadOrderAlerts()
      .then((next) => {
        if (!live) return;
        setAlerts(next);
        setDraft(next.extra);
      })
      .catch(() => undefined);
    return () => {
      live = false;
    };
  }, [storeId]);

  if (!alerts) return null;

  const clean = adding.trim().toLowerCase();
  const canAdd = EMAIL_RE.test(clean) && !draft.includes(clean) && !alerts.owners.includes(clean) && draft.length < MAX;
  const dirty = draft.join(",") !== alerts.extra.join(",");

  async function save(next: string[]) {
    setBusy("save");
    try {
      const saved = await saveOrderAlerts(next);
      setAlerts(saved);
      setDraft(saved.extra);
      setAdding("");
      toast("הנמענים נשמרו");
    } catch (problem) {
      toast(problem instanceof Error ? problem.message : "השמירה נכשלה");
    } finally {
      setBusy("");
    }
  }

  async function test() {
    setBusy("test");
    try {
      const result = await sendTestOrderAlert();
      toast(result.sent ? `נשלח מייל בדיקה עם הזמנה #${result.order} ל-${result.sent} כתובות` : "Resend לא קיבל את המייל");
    } catch (problem) {
      toast(problem instanceof Error ? problem.message : "השליחה נכשלה");
    } finally {
      setBusy("");
    }
  }

  return (
    <section className="flex flex-col gap-3 rounded-[14px] bg-white p-4 shadow-[0_0_0_1px_rgba(0,0,0,.08)]">
      <div className="flex items-start gap-3">
        <div className="flex-1">
          <h2 className="m-0 text-[15px] font-semibold">מייל על כל הזמנה חדשה</h2>
          <p className="m-0 mt-1 text-[13px] leading-5 text-[#4a4a4a]">
            מייל מעוצב עם המוצרים, פרטי הלקוח, המשלוח וקישור להזמנה בניהול. נשלח לבעלי החנות ולכתובות שמוסיפים כאן.
          </p>
        </div>
        <button type="button" className={softButton} disabled={busy !== "" || !alerts.ready || dirty} title={alerts.ready ? (dirty ? "קודם שומרים את השינויים" : undefined) : "קודם מחברים את Resend"} onClick={() => void test()}>
          {busy === "test" ? "שולחים…" : "שליחת בדיקה"}
        </button>
      </div>

      <ul className="m-0 flex list-none flex-col gap-1.5 p-0">
        {alerts.owners.map((email) => (
          <li key={email} className="flex items-center gap-2 text-[13px]">
            <bdi dir="ltr" className="flex-1 text-left">{email}</bdi>
            <span className="text-[#616161]">בעלים</span>
          </li>
        ))}
        {draft.map((email) => (
          <li key={email} className="flex items-center gap-2 text-[13px]">
            <bdi dir="ltr" className="flex-1 text-left">{email}</bdi>
            <button type="button" className="border-0 bg-transparent p-0 text-[13px] font-semibold text-[#8e1f0b]" disabled={busy !== ""} onClick={() => setDraft(draft.filter((item) => item !== email))}>הסרה</button>
          </li>
        ))}
      </ul>

      {draft.length < MAX ? (
        <form
          className="flex gap-2"
          onSubmit={(event) => {
            event.preventDefault();
            if (canAdd) {
              setDraft([...draft, clean]);
              setAdding("");
            }
          }}
        >
          <input value={adding} onChange={(event) => setAdding(event.target.value)} type="email" dir="ltr" autoComplete="off" placeholder="manager@yourstore.com" className={field} />
          <button type="submit" className={softButton} disabled={!canAdd || busy !== ""}>הוספה</button>
        </form>
      ) : (
        <p className="m-0 text-[13px] text-[#4a4a4a]">אפשר עד {MAX} כתובות נוספות.</p>
      )}

      {!alerts.ready ? <p className="m-0 rounded-lg bg-[#fff5ea] px-3 py-2 text-[13px] leading-5 text-[#5e4200]">המיילים יישלחו אחרי שמחברים את Resend למעלה.</p> : null}

      {dirty ? (
        <div className="flex justify-end gap-2">
          <button type="button" className={softButton} disabled={busy !== ""} onClick={() => setDraft(alerts.extra)}>ביטול</button>
          <button type="button" className={darkButton} disabled={busy !== ""} onClick={() => void save(draft)}>{busy === "save" ? "שומרים…" : "שמירה"}</button>
        </div>
      ) : null}
    </section>
  );
}
