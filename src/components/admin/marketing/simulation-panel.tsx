"use client";

import { useState } from "react";
import { useAdmin } from "@/components/admin/layout/admin-provider";
import { getStoreIdentity } from "@/data/live/store-identity";
import { getEmail, getSms, saveFlow, type Flow } from "@/data/mock/marketing-session";
import { getSettings } from "@/data/mock/settings-session";
import { deliveryDecision, recordSimulation } from "@/lib/marketing/campaigns";
import { renderEmailDocument, sampleEmailProfile } from "@/lib/marketing/email-document";
import { simulateFlow, simulationDedupeKey, type SimulationProfile, type SimulationResult } from "@/lib/marketing/simulate";

const empty: SimulationProfile = {
  email: "dana@example.test",
  phone: "0500000000",
  name: "דנה לוי",
  subscribed: true,
  opened: false,
  clicked: false,
  inCart: true,
  paid: false,
  quiz: false,
  orders: 0,
  spent: 0,
  segment: "",
};

const STEP_NAMES: Record<string, string> = { email: "מייל", sms: "SMS", wait: "המתנה", cond: "תנאי", ab: "בדיקת A/B", both: "שני מסלולים", end: "סיום", trigger: "טריגר" };

const OUTCOMES: Record<string, string> = {
  yes: "מסלול כן",
  no: "מסלול לא",
  a: "מסלול A",
  b: "מסלול B",
  mail: "מסלול המייל",
  phone: "מסלול ה-SMS",
  wait: "ממתין",
  would_send: "יישלח",
  suppressed: "לא יישלח",
  skipped: "האוטומציה לא מופעלת מהטריגר הזה",
  end: "המסלול נעצר כאן",
};

function waitLabel(minutes: number) {
  if (minutes >= 1440 && minutes % 1440 === 0) return `${minutes / 1440} ימים`;
  if (minutes >= 60 && minutes % 60 === 0) return `${minutes / 60} שעות`;
  return `${minutes} דקות`;
}

export function SimulationPanel({ flow, eventLabel, onClose }: { flow: Flow; eventLabel: string; onClose: () => void }) {
  const { toast } = useAdmin();
  const [profile, setProfile] = useState<SimulationProfile>(empty);
  const [result, setResult] = useState<SimulationResult | null>(null);
  const [running, setRunning] = useState(false);

  async function run() {
    setRunning(true);
    try {
      saveFlow(flow);
      const simulated = await simulateFlow(flow, eventLabel || flow.trigger, profile, (channel, address) => deliveryDecision(channel, address), {
        email: (id) => {
          const email = getEmail(id);
          return email ? renderEmailDocument(email, { ...sampleEmailProfile(getStoreIdentity().name, getSettings().logo), firstName: profile.name.split(" ")[0] || profile.name, fullName: profile.name, email: profile.email }) : null;
        },
        sms: (id) => getSms(id)?.text ?? "",
      });
      const recorded = await recordSimulation({
        flowId: flow.id,
        eventName: eventLabel || flow.trigger,
        recipient: profile.email,
        dedupeKey: simulationDedupeKey(flow.id, eventLabel || flow.trigger, profile.email),
        steps: simulated.steps,
      });
      setResult(simulated);
      toast(recorded.duplicate ? "האירוע כבר סומלץ לנמען הזה ולא רץ שוב" : "הסימולציה נשמרה. לא נשלח אימייל או SMS");
    } catch (error) {
      toast(error instanceof Error ? error.message : "הסימולציה נכשלה");
    } finally {
      setRunning(false);
    }
  }

  return (
    <div className="fixed inset-0 z-40 grid place-items-center bg-black/30 p-4" onClick={onClose}>
      <div className="max-h-[90vh] w-full max-w-[560px] overflow-auto rounded-2xl bg-white p-4 shadow-[0_18px_40px_rgba(0,0,0,.16)]" onClick={(event) => event.stopPropagation()}>
        <div className="flex items-center gap-2">
          <b className="flex-1 text-sm">סימולציה יבשה</b>
          <button type="button" className="border-0 bg-transparent text-sm" onClick={onClose}>סגירה</button>
        </div>
        <p className="text-sm text-[#4a4a4a]">בודקים לאן לקוח עם הפרטים האלה היה הולך באוטומציה «{eventLabel || flow.trigger}». המצב שמסמנים כאן הוא המצב ברגע שהלקוח מגיע לתנאי. שום הודעה לא יוצאת.</p>
        <div className="grid gap-2">
          <input aria-label="אימייל לבדיקה" dir="ltr" className="h-[34px] rounded-[10px] border border-[#c9c9c9] px-3 text-sm" value={profile.email} onChange={(event) => setProfile({ ...profile, email: event.target.value })} />
          <input aria-label="טלפון לבדיקה" dir="ltr" className="h-[34px] rounded-[10px] border border-[#c9c9c9] px-3 text-sm" value={profile.phone} onChange={(event) => setProfile({ ...profile, phone: event.target.value })} />
          <div className="grid grid-cols-2 gap-x-3 gap-y-1.5">
            {([
              ["subscribed", "מנוי לדיוור"],
              ["opened", "פתח את המייל הקודם"],
              ["clicked", "לחץ על קישור"],
              ["inCart", "העגלה עדיין פתוחה"],
              ["paid", "קנה מאז שנכנס"],
              ["quiz", "ענה על השאלון"],
            ] as const).map(([key, label]) => (
              <label key={key} className="flex items-center gap-2 text-sm"><input type="checkbox" checked={profile[key] === true} onChange={(event) => setProfile({ ...profile, [key]: event.target.checked })} />{label}</label>
            ))}
          </div>
          <div className="grid grid-cols-2 gap-2">
            <label className="text-sm">מספר הזמנות<input className="mt-1 h-[34px] w-full rounded-[10px] border border-[#c9c9c9] px-3" inputMode="numeric" value={profile.orders} onChange={(event) => setProfile({ ...profile, orders: Number(event.target.value.replace(/[^\d]/g, "")) || 0 })} /></label>
            <label className="text-sm">סכום רכישות<input className="mt-1 h-[34px] w-full rounded-[10px] border border-[#c9c9c9] px-3" inputMode="numeric" value={profile.spent} onChange={(event) => setProfile({ ...profile, spent: Number(event.target.value.replace(/[^\d]/g, "")) || 0 })} /></label>
          </div>
        </div>
        <button type="button" disabled={running} className="mt-3 h-9 rounded-[10px] border-0 bg-[#1a1a1a] px-4 text-sm font-semibold text-white" onClick={() => void run()}>{running ? "מריץ…" : "הרצת סימולציה"}</button>
        {result ? (
          <ol className="m-0 mt-3 list-none p-0">
            {result.steps.map((step, index) => (
              <li key={`${step.stepType}-${index}`} className="border-t border-[#f1f1f1] py-2 text-sm">
                <b>{STEP_NAMES[step.stepType] ?? step.stepType}</b> · {OUTCOMES[step.outcome] ?? step.outcome}
                {step.outcome === "suppressed" ? ` (${String(step.detail.reason ?? "")})` : ""}
                {step.outcome === "wait" ? ` ${waitLabel(Number(step.detail.minutes ?? 0))}` : ""}
              </li>
            ))}
          </ol>
        ) : null}
      </div>
    </div>
  );
}
