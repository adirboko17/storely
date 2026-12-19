import type { Metadata } from "next";
import { Suspense } from "react";
import { createSupabasePublicClient } from "@/lib/supabase/service";
import { SmsUnsubscribeForm } from "./unsubscribe-form";

export const metadata: Metadata = { title: "הסרה מרשימת ה-SMS", robots: { index: false, follow: false } };

type Status = { ok: boolean; storeName: string; phone: string; unsubscribed: boolean };

async function readStatus(code: string): Promise<Status> {
  const empty = { ok: false, storeName: "", phone: "", unsubscribed: false };
  if (!/^[A-Za-z0-9]{6,16}$/.test(code)) return empty;
  const { data, error } = await createSupabasePublicClient().rpc("sms_unsubscribe_status", { link_code: code });
  if (error || !data || typeof data !== "object") return empty;
  const record = data as Record<string, unknown>;
  return {
    ok: record.ok === true,
    storeName: typeof record.storeName === "string" ? record.storeName : "",
    phone: typeof record.phone === "string" ? record.phone : "",
    unsubscribed: record.unsubscribed === true,
  };
}

async function Unsubscribe({ params }: { params: Promise<{ code: string }> }) {
  const { code } = await params;
  const status = await readStatus(code);
  return (
    <section className="w-full max-w-[440px] rounded-2xl bg-white p-7 shadow-[0_0_0_1px_rgba(0,0,0,.08)]">
      {status.ok ? (
        <>
          <h1 className="m-0 text-xl font-bold">הסרה מרשימת ה-SMS</h1>
          <p className="m-0 mt-2 text-sm text-[#616161]" dir="ltr">{status.phone}</p>
          <SmsUnsubscribeForm code={code} storeName={status.storeName} done={status.unsubscribed} />
        </>
      ) : (
        <>
          <h1 className="m-0 text-xl font-bold">הקישור לא תקין</h1>
          <p className="m-0 mt-3 text-[15px] leading-7 text-[#303030]">אפשר להשתמש בקישור ההסרה שמופיע בסוף ההודעה.</p>
        </>
      )}
    </section>
  );
}

export default function SmsUnsubscribePage({ params }: { params: Promise<{ code: string }> }) {
  return (
    <main className="flex min-h-dvh items-center justify-center bg-[#f4f4f4] px-4 text-[#1a1a1a]">
      <Suspense fallback={null}>
        <Unsubscribe params={params} />
      </Suspense>
    </main>
  );
}
