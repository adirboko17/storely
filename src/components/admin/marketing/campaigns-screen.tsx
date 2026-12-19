"use client";

import { useRouter } from "next/navigation";
import { useEffect, useState } from "react";
import { darkButton } from "@/components/admin/orders/chrome";
import { useAdmin } from "@/components/admin/layout/admin-provider";
import { rate } from "@/data/live/email-delivery";
import { formatInteger, formatMoney0 } from "@/lib/formatting/money";
import { audienceLabel, campaignStatusLabel, channelName, duplicateCampaign, listCampaigns, loadCampaignStats, saveCampaign, type CampaignStats, type CampaignStatus, type MarketingCampaign } from "@/lib/marketing/campaigns";

const STATUS_TONE: Record<CampaignStatus, string> = {
  draft: "bg-[#ebebeb] text-[#303030]",
  scheduled: "bg-[#eaf4ff] text-[#00366d]",
  sending: "bg-[#fff5ea] text-[#5e4200]",
  sent: "bg-[#e3f1df] text-[#0c5132]",
  cancelled: "bg-[#ebebeb] text-[#616161]",
};

const columns = "grid-cols-[minmax(0,1fr)_150px_150px_90px_90px_100px_80px]";

export function CampaignsScreen() {
  const router = useRouter();
  const { toast } = useAdmin();
  const [campaigns, setCampaigns] = useState<MarketingCampaign[] | null>(null);
  const [stats, setStats] = useState<Map<string, CampaignStats>>(new Map());

  useEffect(() => {
    let alive = true;
    Promise.all([listCampaigns(), loadCampaignStats()]).then(([rows, results]) => {
      if (!alive) return;
      setCampaigns(rows);
      setStats(results);
    }).catch((error: Error) => toast(error.message));
    return () => { alive = false; };
  }, [toast]);

  async function create() {
    try {
      const campaign = await saveCampaign({ name: "קמפיין חדש", channel: "email", messageId: null, smsId: "", audience: "subscribed", lookbackDays: null });
      router.push(`/admin/marketing/campaigns/${campaign.id}`);
    } catch (error) {
      toast(error instanceof Error ? error.message : "לא הצלחנו ליצור קמפיין");
    }
  }

  async function copy(campaign: MarketingCampaign) {
    try {
      const next = await duplicateCampaign(campaign);
      toast("הקמפיין שוכפל כטיוטה");
      router.push(`/admin/marketing/campaigns/${next.id}`);
    } catch (error) {
      toast(error instanceof Error ? error.message : "לא הצלחנו לשכפל");
    }
  }

  const rows = campaigns ?? [];
  return (
    <div className="flex min-h-full flex-col">
      <div className="mx-auto flex w-full max-w-[1100px] flex-col gap-4 px-5 py-4">
        <div className="flex items-center gap-2">
          <h1 className="m-0 flex-1 text-[15px] font-bold">קמפיינים</h1>
          <button type="button" className={darkButton} onClick={() => void create()}>קמפיין חדש</button>
        </div>
        <p className="m-0 text-sm text-[#4a4a4a]">קמפיין הוא שליחה אחת של מייל או SMS לקהל, עכשיו או במועד שתבחרו. נשלח רק למי שאישר לקבל דיוור.</p>
        <div className="overflow-x-auto rounded-[14px] bg-white shadow-[0_0_0_1px_rgba(0,0,0,.08)]">
          <div className="min-w-[860px]">
            <div className={`grid h-[34px] ${columns} items-center gap-2.5 bg-[#f7f7f7] px-4 text-[13px] font-semibold text-[#4a4a4a]`}>
              <span>שם</span><span>קהל</span><span>מועד</span><span>נשלחו</span><span>פתיחה / הקלקה</span><span>הכנסות</span><span />
            </div>
            {campaigns === null ? <div className="px-4 py-6 text-sm text-[#4a4a4a]">טוען קמפיינים…</div> : null}
            {campaigns && rows.length === 0 ? <div className="px-4 py-6 text-sm text-[#4a4a4a]">עדיין אין קמפיינים.</div> : null}
            {rows.map((campaign) => {
              const result = stats.get(campaign.id);
              const sent = result?.sent ?? 0;
              const sms = campaign.channel === "sms";
              return (
                <div key={campaign.id} className={`grid cursor-pointer ${columns} items-center gap-2.5 border-t border-[#f1f1f1] px-4 py-2.5 hover:bg-[#f7f7f7]`} onClick={() => router.push(`/admin/marketing/campaigns/${campaign.id}`)}>
                  <div className="min-w-0">
                    <b className="block truncate">{campaign.name}</b>
                    <span className="mt-0.5 flex items-center gap-1.5 text-xs text-ink-secondary">
                      <span className={`inline-flex h-5 items-center rounded px-1.5 font-semibold ${STATUS_TONE[campaign.status]}`}>{campaignStatusLabel(campaign.status)}</span>
                      {channelName(campaign.channel)}
                    </span>
                  </div>
                  <span className="truncate text-sm">{campaign.savedSegmentName ?? audienceLabel(campaign.audience)}</span>
                  <span className="text-sm">{campaign.scheduledAt ? new Date(campaign.scheduledAt).toLocaleString("he-IL", { day: "numeric", month: "numeric", hour: "2-digit", minute: "2-digit" }) : "—"}</span>
                  <span className="text-sm">{sent ? formatInteger(sent) : "—"}</span>
                  <span className="text-sm">{sent ? `${sms ? "—" : rate(result?.opened ?? 0, sent)} / ${rate(result?.clicked ?? 0, sent)}` : "—"}</span>
                  <span className="text-sm">{result?.revenue ? formatMoney0(result.revenue) : "—"}</span>
                  <button type="button" className="h-7 justify-self-start rounded-lg border-0 bg-[#f1f1f1] px-2.5 text-[12px] font-semibold" onClick={(event) => { event.stopPropagation(); void copy(campaign); }}>שכפול</button>
                </div>
              );
            })}
          </div>
        </div>
      </div>
    </div>
  );
}
