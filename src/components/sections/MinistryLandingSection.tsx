"use client";

import { Building2, ChevronRight, DoorOpen } from "lucide-react";
import { Button } from "@/components/ui/button";
import { SectionShell } from "@/components/shared/SectionShell";
import { studyBibleDarkClasses } from "@/lib/theme/study-bible-dark";
import { cn } from "@/lib/utils";

export function MinistryLandingSection({
  congregation, canOpenBusiness, onHouseToHouse, onBusiness,
}: {
  congregation: string | null;
  canOpenBusiness: boolean;
  onHouseToHouse: () => void;
  onBusiness: () => void;
}) {
  return (
    <SectionShell motionKey="ministry" className={cn(
      "min-h-0 flex-1 overflow-y-auto overscroll-none pt-[calc(max(env(safe-area-inset-top),var(--device-safe-top,0px))+20px)] pb-[calc(max(env(safe-area-inset-bottom),0px)+90px)]",
      studyBibleDarkClasses.page
    )}>
      <div className="mx-auto w-full max-w-2xl space-y-4">
        <header className="space-y-1">
          <h1 className="text-2xl font-semibold">Ministry</h1>
          <p className={cn("text-sm", studyBibleDarkClasses.muted)}>{congregation ?? "No congregation assigned"}</p>
        </header>
        <div className="grid gap-2" aria-label="Ministry options">
          {congregation && (
            <Button variant="outline" onClick={onHouseToHouse}
              className={cn("h-auto min-h-14 w-full justify-start gap-3 whitespace-normal px-3 py-2 text-left", studyBibleDarkClasses.card, studyBibleDarkClasses.cardHover)}>
              <DoorOpen aria-hidden className="size-5 shrink-0" />
              <span className="min-w-0 flex-1">
                <span className="block font-semibold">House-to-house</span>
                <span className={cn("block text-sm font-normal", studyBibleDarkClasses.muted)}>Open your congregation’s ministry contacts</span>
              </span>
              <ChevronRight aria-hidden className="size-4 shrink-0" />
            </Button>
          )}
          {canOpenBusiness && (
            <Button variant="outline" onClick={onBusiness}
              className={cn("h-auto min-h-14 w-full justify-start gap-3 whitespace-normal px-3 py-2 text-left", studyBibleDarkClasses.card, studyBibleDarkClasses.cardHover)}>
              <Building2 aria-hidden className="size-5 shrink-0" />
              <span className="min-w-0 flex-1">
                <span className="block font-semibold">Business witnessing</span>
                <span className={cn("block text-sm font-normal", studyBibleDarkClasses.muted)}>Establishments, contacts and the existing map</span>
              </span>
              <ChevronRight aria-hidden className="size-4 shrink-0" />
            </Button>
          )}
          {!congregation && !canOpenBusiness && (
            <p className={studyBibleDarkClasses.muted}>Ministry contacts appear after you join a congregation.</p>
          )}
        </div>
      </div>
    </SectionShell>
  );
}
