"use client";

import { useState } from "react";
import { confirmUnsubscribe } from "./actions";

export function UnsubscribeForm({ token, storeName, done }: { token: string; storeName: string; done: boolean }) {
  const [state, setState] = useState<"idle" | "busy" | "done" | "error">(done ? "done" : "idle");

  async function submit() {
    setState("busy");
    const result = await confirmUnsubscribe(token);
    setState(result.ok ? "done" : "error");
  }

  if (state === "done") {
    return (
      <p className="m-0 mt-4 text-[15px] leading-7 text-[#303030]">
        הוסרת מרשימת התפוצה של {storeName}. לא נשלח אליך יותר מיילים שיווקיים. מיילים על הזמנות שביצעת ימשיכו להגיע.
      </p>
    );
  }

  return (
    <>
      <p className="m-0 mt-4 text-[15px] leading-7 text-[#303030]">
        אחרי האישור לא נשלח אליך יותר מבצעים ועדכונים במייל מ{storeName}.
      </p>
      <button
        type="button"
        disabled={state === "busy"}
        onClick={() => void submit()}
        className="mt-6 h-11 w-full rounded-xl border-0 bg-[#1a1a1a] px-5 text-[15px] font-semibold text-white disabled:opacity-60"
      >
        {state === "busy" ? "מסירים…" : "הסרה מרשימת התפוצה"}
      </button>
      {state === "error" ? <p className="m-0 mt-3 text-sm text-[#8e1f0b]">לא הצלחנו להסיר. נסו שוב בעוד רגע.</p> : null}
    </>
  );
}
