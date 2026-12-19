"use client";

import { useEffect, useState } from "react";
import { loadCustomerQuiz, type CustomerQuizDetails } from "@/lib/marketing/customer-segments";

export function CustomerQuizCard({ email }: { email: string }) {
  const [state, setState] = useState<{ email: string; quiz: CustomerQuizDetails | null } | null>(null);

  useEffect(() => {
    let alive = true;
    loadCustomerQuiz(email)
      .then((quiz) => {
        if (alive) setState({ email, quiz });
      })
      .catch(() => {
        if (alive) setState({ email, quiz: null });
      });
    return () => {
      alive = false;
    };
  }, [email]);

  const quiz = state?.email === email ? state.quiz : null;
  if (!quiz) return null;
  const answered = new Date(quiz.updatedAt).toLocaleDateString("he-IL");

  return (
    <>
      <div className="h-px bg-[#e3e3e3]" />
      <div className="flex flex-col gap-1.5">
        <span className="text-[#4a4a4a]">תשובות בשאלון · {answered}</span>
        {quiz.answers.length ? quiz.answers.map((item) => (
          <span key={item.question}>
            <span className="text-[#4a4a4a]">{item.question} </span>
            <b className="font-semibold">{item.answer}</b>
          </span>
        )) : <span>ענתה על השאלון לפני שנשמרו התשובות המלאות</span>}
        {quiz.pregnancyWeek ? <span>שבוע הריון: {quiz.pregnancyWeek}</span> : null}
        {quiz.products.length ? <span>הומלץ: {quiz.products.join(", ")}</span> : null}
        <span className="text-[13px] text-[#4a4a4a]">{quiz.marketingConsent ? "אישרה דיוור בשאלון" : "לא אישרה דיוור בשאלון"}</span>
      </div>
    </>
  );
}
