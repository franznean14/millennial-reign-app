"use client";

import { HomeSummary } from "@/components/home/HomeSummary";
import { DesktopHomeSummary } from "@/components/home/DesktopHomeSummary";
import { CallHistory } from "@/components/home/CallHistory";
import { HomeTodoCard } from "@/components/home/HomeTodoCard";
import { UpcomingEvents } from "@/components/home/UpcomingEvents";
import { useSPA } from "@/components/SPAProvider";
import { cn } from "@/lib/utils";
import { useState, useSyncExternalStore } from "react";
import type { VisitRecord } from "@/lib/utils/visit-history";

const homeTabletQuery = "(min-width: 768px)";
const homeWideQuery = "(min-width: 1280px)";

function subscribeToHomeViewport(onChange: () => void) {
  const queries = [window.matchMedia(homeTabletQuery), window.matchMedia(homeWideQuery)];
  for (const query of queries) query.addEventListener("change", onChange);
  return () => {
    for (const query of queries) query.removeEventListener("change", onChange);
  };
}

function getHomeViewport() {
  if (window.matchMedia(homeWideQuery).matches) return "wide";
  return window.matchMedia(homeTabletQuery).matches ? "tablet" : "phone";
}

function getServerHomeViewport(): ReturnType<typeof getHomeViewport> {
  return "phone";
}

function getHomeDateRanges() {
  // Calculate date ranges based on current date
  const now = new Date();
  const y = now.getFullYear();
  const m = now.getMonth();

  const ymd = (yy: number, mmIndex: number, dd: number) => {
    const mm = String(mmIndex + 1).padStart(2, "0");
    const ddStr = String(dd).padStart(2, "0");
    return `${yy}-${mm}-${ddStr}`;
  };

  const monthStart = ymd(y, m, 1);
  const nextMonthStart = m === 11 ? ymd(y + 1, 0, 1) : ymd(y, m + 1, 1);
  const serviceYearStart = m >= 8 ? ymd(y, 8, 1) : ymd(y - 1, 8, 1);
  const serviceYearEnd = m >= 8 ? ymd(y + 1, 8, 1) : ymd(y, 8, 1);

  return {
    monthStart,
    nextMonthStart,
    serviceYearStart,
    serviceYearEnd,
  };
}

interface HomeViewProps {
  userId: string;
  onVisitClick?: (visit: VisitRecord) => Promise<void>;
  onNavigateToCongregation?: () => void;
  onNavigateToBusinessWithStatus?: (
    tab: "establishments" | "contacts",
    status: string,
    areas?: string | string[]
  ) => void;
  onNavigateToBusiness?: () => void;
  onNavigateToTodoCall?: (params: { establishmentId?: string; contactId?: string }) => void;
  homeTab?: 'summary' | 'events';
  bwiAreaFilter: string[];
  onBwiAreaChange: (areas: string[]) => void;
}

export function HomeView({
  userId,
  onVisitClick,
  onNavigateToCongregation,
  onNavigateToBusinessWithStatus,
  onNavigateToTodoCall,
  homeTab = 'summary',
  bwiAreaFilter,
  onBwiAreaChange,
}: HomeViewProps) {
  const { userPermissions } = useSPA();
  const showBwi = userPermissions.showBusiness;

  const [dateRanges] = useState(getHomeDateRanges);
  // Read the actual viewport on the first client render. CSS-hidden copies would
  // still mount, load data and subscribe to realtime.
  const viewport = useSyncExternalStore(
    subscribeToHomeViewport,
    getHomeViewport,
    getServerHomeViewport,
  );
  const isTabletUp = viewport !== "phone";
  const fabBridgeLayout = viewport === "wide" ? "xlAndUp" : "belowXl";
  const Summary = isTabletUp ? DesktopHomeSummary : HomeSummary;

  // Keep the stateful Calls and To-Do cards mounted when their order changes.
  const calls = showBwi ? (
    <CallHistory
      key="calls"
      userId={userId}
      onVisitClick={onVisitClick}
      onNavigateToBusinessWithStatus={onNavigateToBusinessWithStatus}
      bwiAreaFilter={bwiAreaFilter}
      onBwiAreaChange={onBwiAreaChange}
      fabBridgeLayout={fabBridgeLayout}
      presentation={isTabletUp ? "calls" : "tabs"}
      className="min-w-0 md:h-full md:min-h-0"
    />
  ) : null;
  const todos = (
    <HomeTodoCard
      key="todos"
      userId={userId}
      fabBridgeLayout={fabBridgeLayout}
      onNavigateToTodoCall={onNavigateToTodoCall}
      className="min-w-0 md:h-full md:min-h-0"
      headerVariant={isTabletUp ? "bar" : undefined}
    />
  );

  return (
    <div className="space-y-4 md:space-y-5 w-full max-w-full overflow-x-hidden">
      {homeTab === "summary" ? (
        <div
          className={cn(
            "flex flex-col gap-4 md:grid md:items-start",
            showBwi ? "md:grid-cols-3" : "md:grid-cols-2"
          )}
        >
          <div className="min-w-0 min-h-0">
            <Summary
              userId={userId}
              {...dateRanges}
              onNavigateToCongregation={onNavigateToCongregation}
            />
          </div>
          {showBwi && isTabletUp ? (
            <div className="min-w-0 min-h-0">
              <CallHistory
                userId={userId}
                onVisitClick={onVisitClick}
                onNavigateToBusinessWithStatus={onNavigateToBusinessWithStatus}
                bwiAreaFilter={bwiAreaFilter}
                onBwiAreaChange={onBwiAreaChange}
                presentation="summary"
              />
            </div>
          ) : null}
          <div
            className={cn(
              "flex min-w-0 min-h-0 flex-col gap-4 md:grid md:h-[calc(100lvh-max(env(safe-area-inset-top),var(--device-safe-top,0px))-224px)] md:min-h-[480px]",
              showBwi ? "md:grid-rows-2" : "md:grid-rows-1"
            )}
          >
            {isTabletUp ? [todos, calls] : [calls, todos]}
          </div>
        </div>
      ) : null}

      {homeTab === "events" ? (
        <div
          className={cn(
            "block min-w-0 md:grid md:items-start md:gap-4",
            showBwi ? "md:grid-cols-3" : "md:grid-cols-2"
          )}
        >
          {/* Tablet / iPad: same column width as Summary (1 of 3), not full bleed */}
          <div className="min-w-0">
            <UpcomingEvents userId={userId} />
          </div>
        </div>
      ) : null}
      {/* FAB handled by UnifiedFab */}
    </div>
  );
}
