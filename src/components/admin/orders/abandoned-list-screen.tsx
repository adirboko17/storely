"use client";

import { useRouter } from "next/navigation";
import { useState, useSyncExternalStore } from "react";
import { useAdmin } from "@/components/admin/layout/admin-provider";
import { useAdminSlice } from "@/components/admin/slice-pending";
import { checkoutRecoveryHref, getStoreIdentity, getStoreIdentityVersion, subscribeStoreIdentity } from "@/data/live/store-identity";
import { ColumnsButton, IndexDock, SearchField, darkButton, menuItem, menuPanel } from "@/components/admin/orders/chrome";
import { Icon } from "@/components/ui/icon";
import {
  getOrderSessionVersion,
  listLiveCheckouts,
  markCheckoutsSent,
  subscribeOrderSession,
  type LiveCheckout,
} from "@/data/mock/order-session";
import { abandonedSlug, checkoutLabel } from "@/data/mock/abandoned";
import { formatMoney } from "@/lib/formatting/money";

type StatusFilter = "open" | "done" | "all";

const PAGE_SIZE = 50;

const STATUS_OPTIONS: Array<{ id: StatusFilter; label: string }> = [
  { id: "open", label: "לא הושלמו" },
  { id: "done", label: "שוחזרו" },
  { id: "all", label: "כל העגלות" },
];

function emailBadge(checkout: LiveCheckout) {
  return checkout.sent
    ? { label: "נשלח", background: "#cdfee1", color: "#0c5132" }
    : { label: "לא נשלח", background: "#ffd6a4", color: "#5e4200" };
}

function recoveryBadge(checkout: LiveCheckout) {
  if (checkout.held?.length) return { label: "שולם · ממתין לבדיקה", background: "#fedad9", color: "#8e1f0b" };
  return checkout.recovered
    ? { label: "שוחזרה", background: "#cdfee1", color: "#0c5132" }
    : { label: "לא שוחזרה", background: "#ffd6a4", color: "#5e4200" };
}

export function AbandonedListScreen() {
  const router = useRouter();
  const { menu, toggleMenu, closeMenu, toast } = useAdmin();
  useSyncExternalStore(subscribeOrderSession, getOrderSessionVersion, () => 0);
  useSyncExternalStore(subscribeStoreIdentity, getStoreIdentityVersion, () => 0);
  const hostname = getStoreIdentity().hostname;
  const checkoutsReady = useAdminSlice("checkouts");
  const checkouts = listLiveCheckouts();
  const heldCount = checkouts.filter((checkout) => checkout.held?.length).length;
  const [status, setStatus] = useState<StatusFilter>("open");
  const [query, setQuery] = useState("");
  const [page, setPage] = useState(0);
  const [selected, setSelected] = useState<string[]>([]);
  const rows = checkouts.filter((checkout) => {
    if (status === "open" && checkout.recovered) return false;
    if (status === "done" && !checkout.recovered) return false;
    const needle = query.trim();
    if (needle && !checkout.name.includes(needle) && !checkout.email.includes(needle) && !checkout.id.includes(needle) && !checkoutLabel(checkout.id).includes(needle)) return false;
    return true;
  });
  const pageCount = Math.max(1, Math.ceil(rows.length / PAGE_SIZE));
  const safePage = Math.min(page, pageCount - 1);
  const visible = rows.slice(safePage * PAGE_SIZE, safePage * PAGE_SIZE + PAGE_SIZE);
  const from = rows.length ? safePage * PAGE_SIZE + 1 : 0;
  const to = rows.length ? safePage * PAGE_SIZE + visible.length : 0;
  const ids = visible.map((checkout) => checkout.id);
  const allSelected = ids.length > 0 && ids.every((id) => selected.includes(id));
  const statusLabel = STATUS_OPTIONS.find((item) => item.id === status)?.label ?? "לא הושלמו";

  function toggleAll() {
    setSelected(allSelected ? [] : ids);
  }

  return (
    <div data-screen-label="Abandoned checkouts" className="flex min-h-full flex-col">
      <div className="flex flex-wrap items-center gap-2 px-3.5 pt-2.5 pb-2">
        <Icon name="cart" size={18} className="text-ink" />
        <h1 className="m-0 text-[15px] font-bold">עגלות נטושות</h1>
        <div className="relative z-30 flex-1">
          <button type="button" className="inline-flex h-[30px] items-center gap-1 rounded-[10px] border-0 bg-white px-3 text-sm font-medium text-ink shadow-[0_0_0_1px_rgba(0,0,0,.1),0_1px_1px_rgba(0,0,0,.04)] hover:bg-[#f7f7f7]" onClick={() => toggleMenu("abSt")}>
            {statusLabel}
            <svg viewBox="0 0 20 20" width="14" height="14" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" aria-hidden>
              <path d="M6 8l4 4 4-4" />
            </svg>
          </button>
          {menu === "abSt" ? (
            <div className={`${menuPanel("start")} w-[180px]`}>
              {STATUS_OPTIONS.map((item) => (
                <button
                  key={item.id}
                  type="button"
                  className={menuItem}
                  style={{ background: status === item.id ? "#f1f1f1" : "transparent" }}
                  onClick={() => {
                    setStatus(item.id);
                    setPage(0);
                    setSelected([]);
                    closeMenu();
                  }}
                >
                  {item.label}
                </button>
              ))}
            </div>
          ) : null}
        </div>
        <button type="button" className={darkButton} onClick={() => toast(`קובץ CSV יישלח אל ${getStoreIdentity().ownerEmail}`)}>
          ייצוא
        </button>
      </div>

      {heldCount ? (
        <div className="mx-3 mb-2 rounded-xl bg-[#fedad9] px-4 py-3 text-sm text-[#8e1f0b]">
          {heldCount === 1 ? "יש עגלה אחת" : `יש ${heldCount} עגלות`} שבהן Hyp אישר חיוב אבל לא נוצרה הזמנה. פתחו את העגלה כדי ליצור הזמנה או לסמן שהתשלום טופל.
        </div>
      ) : null}

      <div className="mx-3 flex min-h-[42px] flex-wrap items-center gap-1.5 rounded-xl bg-white p-1.5 shadow-[0_0_0_1px_rgba(0,0,0,.08)]">
        {selected.length === 0 ? (
          <>
            <button type="button" className="inline-flex h-[30px] items-center gap-1 rounded-lg border-0 bg-transparent px-2 text-sm font-semibold text-ink hover:bg-[#f1f1f1]">
              הכל
              <svg viewBox="0 0 20 20" width="14" height="14" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round" aria-hidden>
                <path d="M7 8l3-3 3 3M7 12l3 3 3-3" />
              </svg>
            </button>
            <SearchField value={query} onChange={(value) => { setQuery(value); setPage(0); }} />
            <ColumnsButton onClick={() => toast("בחירת עמודות תתווסף בשלב הבא")} />
          </>
        ) : (
          <div className="flex flex-wrap items-center gap-2 px-1.5">
            <input type="checkbox" checked={allSelected} onChange={toggleAll} className="m-0 size-4 cursor-pointer accent-[#303030]" />
            <span className="me-2 font-semibold">{selected.length} נבחרו</span>
            <button
              type="button"
              className="h-7 rounded-lg border-0 bg-white px-2.5 text-[13px] font-semibold text-ink shadow-[0_0_0_1px_#d4d4d4]"
              onClick={() => {
                const idsToSend = selected;
                markCheckoutsSent(idsToSend);
                setSelected([]);
                toast(`נשלחו ${idsToSend.length} הודעות שחזור`);
              }}
            >
              שליחת דוא״ל שחזור
            </button>
          </div>
        )}
      </div>

      <div className="mx-3 mt-2 overflow-x-auto rounded-[10px]">
        <table className="w-full min-w-[1080px] border-collapse text-sm">
          <thead>
            <tr className="text-[13px] text-[#4a4a4a]">
              <th className="w-10 bg-[#f3f3f3] px-2.5" style={{ borderRadius: "0 10px 10px 0" }}>
                <input type="checkbox" checked={allSelected} onChange={toggleAll} className="m-0 size-4 cursor-pointer accent-[#303030] align-middle" />
              </th>
              {["עגלה", "נוצרה", "שם הלקוח", "סטטוס דוא״ל", "אזור", "סטטוס שחזור"].map((label) => (
                <th key={label} className="h-8 bg-[#f3f3f3] px-2.5 text-start font-semibold whitespace-nowrap">
                  {label}
                </th>
              ))}
              <th className="h-8 bg-[#f3f3f3] pe-4 ps-2.5 text-end font-semibold whitespace-nowrap" style={{ borderRadius: "10px 0 0 10px" }}>
                סכום
              </th>
            </tr>
          </thead>
          <tbody>
            {visible.map((checkout) => {
              const email = emailBadge(checkout);
              const recovery = recoveryBadge(checkout);
              const chosen = selected.includes(checkout.id);
              return (
                <tr
                  key={checkout.id}
                  onClick={() => router.push(`/admin/orders/abandoned/${abandonedSlug(checkout.id)}`)}
                  className="h-11 cursor-pointer border-b border-[#ebebeb] hover:bg-[#f7f7f7]"
                  style={{ background: chosen ? "#f1f1f1" : "#fff" }}
                >
                  <td className="px-2.5" onClick={(event) => event.stopPropagation()}>
                    <input
                      type="checkbox"
                      checked={chosen}
                      onChange={() => setSelected((current) => (current.includes(checkout.id) ? current.filter((id) => id !== checkout.id) : [...current, checkout.id]))}
                      className="m-0 size-4 cursor-pointer accent-[#303030] align-middle"
                    />
                  </td>
                  <td className="px-2.5 whitespace-nowrap">
                    <span dir="ltr" className="font-semibold underline">{checkoutLabel(checkout.id)}</span>
                    <button
                      type="button"
                      className="ms-2 text-[13px] text-[#0b57d0] underline"
                      onClick={(event) => {
                        event.stopPropagation();
                        const link = checkoutRecoveryHref(hostname, checkout.id);
                        if (!link) {
                          toast("לחנות עדיין אין כתובת, אז אין קישור לשלוח");
                          return;
                        }
                        void navigator.clipboard.writeText(link).then(() => toast("קישור העגלה הועתק")).catch(() => toast("לא הצלחנו להעתיק"));
                      }}
                    >
                      קישור
                    </button>
                  </td>
                  <td className="px-2.5 whitespace-nowrap">{checkout.date}</td>
                  <td dir="auto" className="px-2.5 text-right whitespace-nowrap underline">
                    {checkout.name}
                  </td>
                  <td className="px-2.5">
                    <span className="inline-flex h-5 items-center rounded-md px-[7px] text-[13px] font-medium whitespace-nowrap" style={{ background: email.background, color: email.color }}>
                      {email.label}
                    </span>
                  </td>
                  <td className="px-2.5">{checkout.city || "ישראל"}</td>
                  <td className="px-2.5">
                    <span className="inline-flex h-5 items-center rounded-md px-[7px] text-[13px] font-medium whitespace-nowrap" style={{ background: recovery.background, color: recovery.color }}>
                      {recovery.label}
                    </span>
                  </td>
                  <td dir="ltr" className="py-0 pe-4 ps-2.5 text-left whitespace-nowrap">
                    {formatMoney(checkout.total)}
                  </td>
                </tr>
              );
            })}
          </tbody>
        </table>
      </div>
      {rows.length === 0 ? <div className="mx-3 rounded-b-xl bg-white px-4 py-12 text-center text-ink-secondary">{checkoutsReady ? "אין עגלות נטושות בתצוגה הזו." : "טוען עגלות…"}</div> : null}
      <div className="min-h-4 flex-1" />
      <IndexDock
        pageLabel={rows.length ? `${from}-${to} / ${rows.length}` : "0"}
        onPrevious={safePage > 0 ? () => setPage(safePage - 1) : undefined}
        onNext={safePage + 1 < pageCount ? () => setPage(safePage + 1) : undefined}
      />
    </div>
  );
}
