"use client";

import { useEffect, useState } from "react";
import { Icon } from "@/components/ui/icon";
import { loadRefundInfo, refundStoreOrder, type RefundInfo } from "@/app/admin/orders/returns/actions";
import { getStoreIdentity } from "@/data/live/store-identity";
import { formatMoney } from "@/lib/formatting/money";
import { refundAmount, type ResolvedOrder } from "@/lib/orders/present";

export type RefundResult = { refunded: number; status: string; text: string; amount: number };

const REASONS = ["פריט פגום", "החזרת מוצר", "ביטול הזמנה", "פיצוי ללקוחה"];
const whenFormat = new Intl.DateTimeFormat("he-IL", { day: "numeric", month: "short", hour: "2-digit", minute: "2-digit", timeZone: "Asia/Jerusalem" });

function round(value: number) {
  return Math.round(value * 100) / 100;
}

export function RefundDialog({ order, onClose, onDone }: { order: ResolvedOrder; onClose: () => void; onDone: (result: RefundResult) => void }) {
  const [info, setInfo] = useState<RefundInfo | null>(null);
  const [loadError, setLoadError] = useState("");
  const [mode, setMode] = useState<"full" | "partial">("full");
  const [quantities, setQuantities] = useState<Record<number, number>>({});
  const [includeShip, setIncludeShip] = useState(false);
  const [typed, setTyped] = useState("");
  const [restock, setRestock] = useState(true);
  const [reason, setReason] = useState("");
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    let live = true;
    void loadRefundInfo(getStoreIdentity().storeId, order.id).then((result) => {
      if (!live) return;
      if ("error" in result) setLoadError(result.error);
      else setInfo(result);
    });
    return () => {
      live = false;
    };
  }, [order.id]);

  const remaining = round(Math.max(0, (info ? info.total - info.refunded : order.total - order.refundedAmount)));
  const typedAmount = Number.parseFloat(typed.replace(",", "."));
  const amount = mode === "full" ? remaining : Number.isFinite(typedAmount) ? round(typedAmount) : 0;
  const restockLines = mode === "full"
    ? order.lines.map((line, index) => ({ line: index, quantity: line.quantity }))
    : order.lines.flatMap((_, index) => ((quantities[index] ?? 0) > 0 ? [{ line: index, quantity: quantities[index] }] : []));
  const canRestock = restockLines.length > 0;
  const hyp = info?.hyp === true;

  function suggest(nextQuantities: Record<number, number>, nextShip: boolean) {
    const suggestion = refundAmount(order, nextQuantities, nextShip);
    setTyped(suggestion > 0 ? String(round(suggestion)) : "");
  }

  function confirm() {
    if (busy || !info) return;
    if (amount <= 0) {
      setError("צריך לבחור סכום לזיכוי");
      return;
    }
    if (amount > remaining + 0.005) {
      setError(`אפשר לזכות עד ${formatMoney(remaining)}`);
      return;
    }
    if (reason.trim().length < 2) {
      setError("צריך לכתוב סיבה להחזר");
      return;
    }
    setBusy(true);
    setError("");
    void refundStoreOrder(getStoreIdentity().storeId, order.id, amount, {
      reason: reason.trim(),
      restock: restock && canRestock ? restockLines : [],
      manual: !hyp,
    })
      .then((result) => {
        if ("error" in result) {
          setError(result.error);
          return;
        }
        onDone({ refunded: result.refunded, status: result.status, text: result.text, amount });
      })
      .catch(() => setError("הזיכוי נכשל. כדאי לבדוק ב-Hyp לפני שמנסים שוב."))
      .finally(() => setBusy(false));
  }

  const tab = (on: boolean) =>
    `flex h-12 flex-1 flex-col items-center justify-center rounded-lg border-0 text-sm font-semibold ${on ? "bg-white text-ink shadow-[0_0_0_1px_#303030]" : "bg-transparent text-[#4a4a4a] hover:bg-white/60"}`;

  return (
    <div className="fixed inset-0 z-[60] grid place-items-center bg-black/50 p-4" onClick={busy ? undefined : onClose}>
      <div
        role="dialog"
        aria-modal="true"
        aria-labelledby="refund-title"
        className="flex max-h-[calc(100vh-32px)] w-full max-w-[560px] flex-col overflow-hidden rounded-2xl bg-white shadow-[0_20px_40px_rgba(0,0,0,.25)]"
        onClick={(event) => event.stopPropagation()}
      >
        <div className="flex items-center border-b border-[#e3e3e3] bg-[#f3f3f3] px-4 py-3">
          <h2 id="refund-title" className="m-0 flex-1 text-[15px] font-bold">
            החזר כספי · <span dir="ltr">#{order.id}</span>
          </h2>
          <button type="button" aria-label="סגירה" disabled={busy} onClick={onClose} className="grid size-7 place-items-center rounded-lg border-0 bg-transparent text-[#4a4a4a] hover:bg-[#e3e3e3]">
            <Icon name="close" size={16} strokeWidth={2} />
          </button>
        </div>

        <div className="flex flex-col gap-3.5 overflow-y-auto p-4">
          {loadError ? <div className="rounded-lg bg-[#fee9e8] px-3 py-2 text-[13px] text-[#8e1f0b]">{loadError}</div> : null}
          {info && !hyp ? (
            <div className="rounded-lg bg-[#fff5ea] px-3 py-2 text-[13px] leading-5 text-[#5e4200]">
              ההזמנה הזאת לא שולמה דרך Hyp (למשל הזמנה ישנה מ-Wix), אז אי אפשר לזכות את הכרטיס מכאן. אם החזרת את הכסף במקום אחר, אפשר לרשום את ההחזר כאן כדי שהסטטוס והמלאי יתעדכנו.
            </div>
          ) : null}

          <div className="flex gap-1 rounded-[10px] bg-[#f1f1f1] p-1">
            <button type="button" className={tab(mode === "full")} onClick={() => { setMode("full"); setError(""); }}>
              החזר מלא
              <span dir="ltr" className="text-xs font-normal text-ink-secondary">{formatMoney(remaining)}</span>
            </button>
            <button type="button" className={tab(mode === "partial")} onClick={() => { setMode("partial"); setError(""); }}>
              החזר חלקי
              <span className="text-xs font-normal text-ink-secondary">סכום לבחירתך</span>
            </button>
          </div>

          {mode === "partial" ? (
            <div className="flex flex-col gap-3">
              <label className="flex flex-col gap-1">
                <span className="font-medium">סכום לזיכוי</span>
                <div className="flex h-9 items-center gap-1.5 rounded-lg border border-[#8a8a8a] px-3 focus-within:border-[#1a1a1a]">
                  <span className="text-ink-secondary">₪</span>
                  <input
                    dir="ltr"
                    inputMode="decimal"
                    value={typed}
                    onChange={(event) => { setTyped(event.target.value.replace(/[^\d.,]/g, "")); setError(""); }}
                    placeholder="0.00"
                    className="h-full min-w-0 flex-1 border-0 bg-transparent text-left text-sm outline-none"
                  />
                </div>
                <span className="text-[13px] text-ink-secondary">אפשר לכתוב סכום, או לבחור פריטים והסכום יתמלא לבד. עד {formatMoney(remaining)}.</span>
              </label>
              <div className="flex flex-col gap-2 rounded-[10px] border border-[#ebebeb] p-3">
                <span className="text-[13px] font-semibold text-[#4a4a4a]">לפי פריטים (לא חובה)</span>
                {order.lines.map((line, index) => (
                  <div key={`${line.product.id}-${index}`} className="grid grid-cols-[minmax(0,1fr)_96px] items-center gap-3">
                    <span className="flex min-w-0 flex-col leading-[18px]">
                      <span className="truncate font-semibold">{line.product.title}</span>
                      <span dir="ltr" className="text-right text-xs text-ink-secondary">{formatMoney(line.product.price)}</span>
                    </span>
                    <div className="flex items-center gap-1">
                      <input
                        dir="ltr"
                        type="number"
                        min={0}
                        max={line.quantity}
                        value={quantities[index] ?? 0}
                        onChange={(event) => {
                          const value = Math.max(0, Math.min(line.quantity, Number.parseInt(event.target.value, 10) || 0));
                          const next = { ...quantities, [index]: value };
                          setQuantities(next);
                          suggest(next, includeShip);
                          setError("");
                        }}
                        className="h-8 w-14 rounded-lg border border-[#8a8a8a] px-2 text-right text-sm outline-none"
                      />
                      <span className="text-[13px] text-ink-secondary">/ {line.quantity}</span>
                    </div>
                  </div>
                ))}
                {order.shipCost > 0 ? (
                  <label className="flex cursor-pointer items-center gap-2">
                    <input
                      type="checkbox"
                      checked={includeShip}
                      onChange={(event) => { setIncludeShip(event.target.checked); suggest(quantities, event.target.checked); setError(""); }}
                      className="m-0 size-4 accent-[#303030]"
                    />
                    גם דמי המשלוח ({formatMoney(order.shipCost)})
                  </label>
                ) : null}
              </div>
            </div>
          ) : null}

          {canRestock ? (
            <label className="flex cursor-pointer items-center gap-2">
              <input type="checkbox" checked={restock} onChange={(event) => setRestock(event.target.checked)} className="m-0 size-4 accent-[#303030]" />
              {mode === "full" ? "להחזיר את כל הפריטים למלאי" : "להחזיר את הפריטים שנבחרו למלאי"}
            </label>
          ) : null}

          <label className="flex flex-col gap-1">
            <span className="font-medium">סיבת ההחזר</span>
            <div className="flex flex-wrap gap-1.5">
              {REASONS.map((item) => (
                <button
                  key={item}
                  type="button"
                  onClick={() => { setReason(item); setError(""); }}
                  className="h-7 rounded-full border-0 px-2.5 text-[13px]"
                  style={{ background: reason === item ? "#303030" : "#f1f1f1", color: reason === item ? "#fff" : "#303030" }}
                >
                  {item}
                </button>
              ))}
            </div>
            <textarea
              value={reason}
              onChange={(event) => { setReason(event.target.value.slice(0, 300)); setError(""); }}
              rows={2}
              placeholder="מה קרה? לדוגמה: הבקבוק הגיע שבור"
              className="w-full resize-none rounded-lg border border-[#8a8a8a] px-3 py-2 text-sm outline-none focus:border-[#1a1a1a]"
            />
            <span className="text-[13px] text-ink-secondary">נשמר בציר הזמן של ההזמנה. רק הצוות רואה את זה.</span>
          </label>

          {info?.refunds.length ? (
            <div className="flex flex-col gap-1 text-[13px]">
              <span className="font-semibold text-[#4a4a4a]">החזרים קודמים</span>
              {info.refunds.map((item, index) => (
                <span key={`${item.at}-${index}`} className="text-ink-secondary">
                  <bdi dir="ltr">{formatMoney(item.amount)}</bdi> · {item.at ? whenFormat.format(new Date(item.at)) : ""}{item.reason ? ` · ${item.reason}` : ""}{item.manual ? " · נרשם ידנית" : ""}
                </span>
              ))}
            </div>
          ) : null}

          <div className="flex flex-col gap-1 rounded-[10px] bg-[#f7f7f7] p-3">
            <div className="flex justify-between font-bold">
              <span>{hyp ? "יזוכה ללקוחה" : "יירשם כהוחזר"}</span>
              <span dir="ltr">{formatMoney(amount)}</span>
            </div>
            <div className="text-[13px] text-ink-secondary">
              {hyp ? "הכסף חוזר לכרטיס ששילם, ישירות דרך Hyp. זה לא ניתן לביטול." : "לא יוצא כסף מ-Hyp. רק הסטטוס, הציר והמלאי מתעדכנים."}
            </div>
          </div>
          {error ? <div className="text-[13px] text-[#8e1f0b]">{error}</div> : null}
        </div>

        <div className="flex justify-end gap-2 border-t border-[#e3e3e3] px-4 py-3">
          <button type="button" disabled={busy} onClick={onClose} className="h-8 rounded-lg border-0 bg-white px-3 text-sm font-semibold text-ink shadow-[0_0_0_1px_#d4d4d4,inset_0_-1px_0_#e3e3e3]">
            ביטול
          </button>
          <button
            type="button"
            disabled={busy || !info || amount <= 0}
            onClick={confirm}
            className="h-8 rounded-lg border-0 bg-[#303030] px-3.5 text-sm font-semibold text-white shadow-[inset_0_-1px_0_#000] hover:bg-[#1a1a1a] disabled:opacity-50"
          >
            {busy ? "מזכים…" : hyp ? <>זיכוי <bdi dir="ltr">{formatMoney(amount)}</bdi> דרך Hyp</> : <>רישום החזר <bdi dir="ltr">{formatMoney(amount)}</bdi></>}
          </button>
        </div>
      </div>
    </div>
  );
}
