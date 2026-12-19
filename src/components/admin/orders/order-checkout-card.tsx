"use client";

import { useEffect, useState, useSyncExternalStore } from "react";
import { getStoreIdentity, getStoreIdentityVersion, subscribeStoreIdentity } from "@/data/live/store-identity";
import { createSupabaseBrowserClient } from "@/lib/supabase/browser";

type CheckoutAnswers = {
  recorded: boolean;
  pregnancyWeek: number | null;
  babyBirthDate: string;
  heard: string;
  heardDetail: string;
  marketingConsent: boolean;
};

const DAY = 86400000;
const dateLabel = new Intl.DateTimeFormat("he-IL", { day: "numeric", month: "long", year: "numeric", timeZone: "UTC" });

function parse(value: unknown): CheckoutAnswers | null {
  if (!value || typeof value !== "object" || Array.isArray(value)) return null;
  const row = value as Record<string, unknown>;
  const week = typeof row.pregnancyWeek === "number" ? row.pregnancyWeek : null;
  const birth = typeof row.babyBirthDate === "string" && /^\d{4}-\d{2}-\d{2}$/.test(row.babyBirthDate) ? row.babyBirthDate : "";
  return {
    recorded: row.recorded === true,
    pregnancyWeek: week,
    babyBirthDate: birth,
    heard: typeof row.heard === "string" ? row.heard : "",
    heardDetail: typeof row.heardDetail === "string" ? row.heardDetail : "",
    marketingConsent: row.marketingConsent === true,
  };
}

function count(amount: number, one: string, two: string, many: string) {
  if (amount === 1) return one;
  if (amount === 2) return two;
  return `${amount} ${many}`;
}

function babyAge(days: number) {
  if (days <= 0) return "נולד/ה היום";
  if (days < 14) return count(days, "יום", "יומיים", "ימים");
  if (days < 60) return count(Math.floor(days / 7), "שבוע", "שבועיים", "שבועות");
  if (days < 730) return count(Math.floor(days / 30.44), "חודש", "חודשיים", "חודשים");
  return count(Math.floor(days / 365.25), "שנה", "שנתיים", "שנים");
}

function Row({ label, children }: { label: string; children: React.ReactNode }) {
  return (
    <div className="flex flex-col gap-0.5">
      <span className="text-[13px] text-ink-secondary">{label}</span>
      <span>{children}</span>
    </div>
  );
}

export function OrderCheckoutCard({ orderNumber, orderedAt }: { orderNumber: number; orderedAt?: string }) {
  useSyncExternalStore(subscribeStoreIdentity, getStoreIdentityVersion, getStoreIdentityVersion);
  const storeId = getStoreIdentity().storeId;
  const [loaded, setLoaded] = useState<{ answers: CheckoutAnswers | null; now: number } | null>(null);

  useEffect(() => {
    if (!storeId) return;
    let live = true;
    void createSupabaseBrowserClient()
      .rpc("store_order_checkout", { target_store: storeId, order_no: orderNumber })
      .then(({ data, error }) => {
        if (live && !error) setLoaded({ answers: parse(data), now: Date.now() });
      });
    return () => {
      live = false;
    };
  }, [storeId, orderNumber]);

  const answers = loaded?.answers;
  if (!loaded || !answers) return null;
  const now = loaded.now;
  const hasAny = answers.pregnancyWeek != null || answers.babyBirthDate || answers.heard;
  if (!answers.recorded && !hasAny) return null;

  const ordered = orderedAt ? new Date(orderedAt).getTime() : NaN;
  const sinceOrder = Number.isNaN(ordered) ? 0 : Math.max(0, Math.floor((now - ordered) / DAY));
  const weekNow = answers.pregnancyWeek != null ? answers.pregnancyWeek + Math.floor(sinceOrder / 7) : null;
  const birth = answers.babyBirthDate ? new Date(`${answers.babyBirthDate}T00:00:00Z`) : null;
  const ageDays = birth ? Math.floor((now - birth.getTime()) / DAY) : 0;
  const dueInDays = birth ? Math.ceil((birth.getTime() - now) / DAY) : 0;

  return (
    <section className="flex flex-col gap-2.5 rounded-xl bg-white p-4 shadow-[var(--shadow-card)]">
      <h2 className="m-0 text-sm font-semibold">פרטים מהקופה</h2>
      {answers.pregnancyWeek != null ? (
        <Row label="שבוע הריון">
          שבוע {answers.pregnancyWeek} בזמן ההזמנה
          {weekNow != null && weekNow !== answers.pregnancyWeek ? (
            <span className="block text-[13px] text-ink-secondary">{weekNow > 42 ? "כנראה כבר ילדה" : `היום בערך שבוע ${weekNow}`}</span>
          ) : null}
        </Row>
      ) : null}
      {birth ? (
        <Row label="תאריך הלידה של הבייבי">
          {dateLabel.format(birth)}
          <span className="block text-[13px] text-ink-secondary">
            {dueInDays > 0 ? `תאריך משוער, בעוד ${dueInDays === 1 ? "יום" : `${dueInDays} ימים`}` : `גיל היום: ${babyAge(ageDays)}`}
          </span>
        </Row>
      ) : null}
      <Row label="איך שמעה עלינו">
        {answers.heard ? (answers.heardDetail ? `${answers.heard} · ${answers.heardDetail}` : answers.heard) : <span className="text-ink-secondary">לא ענתה</span>}
      </Row>
      <Row label="דיוור">
        {answers.marketingConsent ? (
          <span className="text-[#0c5132]">אישרה לקבל מיילים ו-SMS</span>
        ) : (
          <span className="text-ink-secondary">לא אישרה בקופה</span>
        )}
      </Row>
    </section>
  );
}
