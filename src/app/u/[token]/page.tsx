import type { Metadata } from "next";
import { Suspense } from "react";
import { createSupabasePublicClient } from "@/lib/supabase/service";
import { UnsubscribeForm } from "./unsubscribe-form";

export const metadata: Metadata = { title: "הסרה מרשימת התפוצה", robots: { index: false, follow: false } };

type Status = { ok: boolean; storeName: string; email: string; unsubscribed: boolean };

async function readStatus(token: string): Promise<Status> {
  const empty = { ok: false, storeName: "", email: "", unsubscribed: false };
  if (!/^[0-9a-f]+\.[0-9a-f]{32}$/.test(token) || token.length > 653) return empty;
  const { data, error } = await createSupabasePublicClient().rpc("unsubscribe_status", { token });
  if (error || !data || typeof data !== "object") return empty;
  const record = data as Record<string, unknown>;
  return {
    ok: record.ok === true,
    storeName: typeof record.storeName === "string" ? record.storeName : "",
    email: typeof record.email === "string" ? record.email : "",
    unsubscribed: record.unsubscribed === true,
  };
}

async function Unsubscribe({ params }: { params: Promise<{ token: string }> }) {
  const { token } = await params;
  const status = await readStatus(token);
  return (
    <section className="w-full max-w-[440px] rounded-2xl bg-white p-7 shadow-[0_0_0_1px_rgba(0,0,0,.08)]">
      {status.ok ? (
        <>
          <h1 className="m-0 text-xl font-bold">הסרה מרשימת התפוצה</h1>
          <p className="m-0 mt-2 text-sm text-[#616161]" dir="ltr">{status.email}</p>
          <UnsubscribeForm token={token} storeName={status.storeName} done={status.unsubscribed} />
        </>
      ) : (
        <>
          <h1 className="m-0 text-xl font-bold">הקישור לא תקין</h1>
          <p className="m-0 mt-3 text-[15px] leading-7 text-[#303030]">אפשר להשתמש בקישור ההסרה שמופיע בתחתית המייל.</p>
        </>
      )}
    </section>
  );
}

export default function UnsubscribePage({ params }: { params: Promise<{ token: string }> }) {
  return (
    <main className="flex min-h-dvh items-center justify-center bg-[#f4f4f4] px-4 text-[#1a1a1a]">
      <Suspense fallback={null}>
        <Unsubscribe params={params} />
      </Suspense>
    </main>
  );
}
