import type { Metadata } from "next";
import { MarketingHomeScreen } from "@/components/admin/marketing/marketing-home-screen";

export const metadata: Metadata = { title: "שיווק" };

export default function MarketingPage() {
  return <MarketingHomeScreen />;
}
