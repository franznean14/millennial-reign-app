"use client";

import type { Dispatch, ReactNode, SetStateAction } from "react";
import { SectionShell } from "@/components/shared/SectionShell";
import { cn } from "@/lib/utils";
import { studyBibleDarkClasses } from "@/lib/theme/study-bible-dark";
import dynamic from "next/dynamic";
import { toast } from "@/components/ui/sonner";
import type { Congregation } from "@/lib/db/congregations";
import type { ContactWithDetails, VisitWithUser } from "@/lib/db/business";
import { CongregationSetup } from "@/components/congregation/CongregationSetup";
import { CongregationView } from "@/components/views/CongregationView";

const CongregationForm = dynamic(() => import("@/components/congregation/CongregationForm").then((m) => m.CongregationForm), {
  ssr: false
});
const FormModal = dynamic(() => import("@/components/shared/FormModal").then((m) => m.FormModal), {
  ssr: false
});
// FAB handled by UnifiedFab

export interface CongregationSectionProps {
  portaledControls: ReactNode;
  profileCongregationId?: string | null;
  cong: Congregation | null;
  admin: boolean;
  isElder: boolean;
  canEdit: boolean;
  congregationInitialTab: "meetings" | "ministry" | "admin" | undefined;
  congregationTab: "meetings" | "ministry" | "admin";
  setCongregationTab: Dispatch<SetStateAction<"meetings" | "ministry" | "admin">>;
  userId: string;
  selectedContact: ContactWithDetails | null;
  selectedContactDetails: {
    contact: ContactWithDetails;
    visits: VisitWithUser[];
    establishment?: { id: string; name: string } | null;
  } | null;
  contactDetailsLoading: boolean;
  onSelectContact: (contact: ContactWithDetails | null) => void;
  onSelectContactDetails: (details: {
    contact: ContactWithDetails;
    visits: VisitWithUser[];
    establishment?: { id: string; name: string } | null;
  } | null) => void;
  onClearSelectedContact: () => void;
  loadContactDetails: (contactId: string) => Promise<void>;
  modalOpen: boolean;
  setModalOpen: Dispatch<SetStateAction<boolean>>;
  setupManager: boolean;
  busy: boolean;
  setBusy: Dispatch<SetStateAction<boolean>>;
  initial: Congregation;
  setCong: Dispatch<SetStateAction<Congregation | null>>;
  saveCongregation: (payload: Congregation) => Promise<Congregation | null>;
}

export function CongregationSection({
  portaledControls,
  profileCongregationId,
  cong,
  admin,
  isElder,
  canEdit,
  congregationInitialTab,
  congregationTab,
  setCongregationTab,
  userId,
  selectedContact,
  selectedContactDetails,
  contactDetailsLoading,
  onSelectContact,
  onSelectContactDetails,
  onClearSelectedContact,
  loadContactDetails,
  modalOpen,
  setModalOpen,
  setupManager,
  busy,
  setBusy,
  initial,
  setCong,
  saveCongregation
}: CongregationSectionProps) {
  return (
    <>
      {portaledControls}
      <SectionShell
        motionKey="congregation"
        className={cn(
          "space-y-6 pb-[calc(max(env(safe-area-inset-bottom),0px)+80px)] pt-[calc(max(env(safe-area-inset-top),var(--device-safe-top,0px))+80px)] md:pt-[calc(max(env(safe-area-inset-top),var(--device-safe-top,0px))+80px)]",
          studyBibleDarkClasses.page
        )}
      >
        <CongregationSetup key={userId} admin={admin} assigned={Boolean(profileCongregationId || cong?.id)} />
        {cong?.id ? (
          <CongregationView
            data={cong}
            onEdit={() => {
              if (!canEdit) return toast.error("You don't have permission to edit");
              setModalOpen(true);
            }}
            canEdit={canEdit}
            canManageCongregationUsers={admin || isElder}
            isElder={isElder}
            initialTab={congregationInitialTab}
            congregationTab={congregationTab}
            onCongregationTabChange={setCongregationTab}
            userId={userId}
            selectedContact={selectedContact}
            selectedContactDetails={selectedContactDetails}
            contactDetailsLoading={contactDetailsLoading}
            onSelectContact={onSelectContact}
            onSelectContactDetails={onSelectContactDetails}
            onClearSelectedContact={onClearSelectedContact}
            loadContactDetails={loadContactDetails}
          />
        ) : (
          <section className="rounded-md border p-4 space-y-2">
            <div className="text-base font-medium">No congregation yet</div>
            <div className="text-sm opacity-70">
              Open a setup permission above if you have one, or ask your congregation’s administrator.
            </div>
          </section>
        )}

        {/* FAB handled by UnifiedFab */}

        <FormModal
          open={modalOpen}
          onOpenChange={setModalOpen}
          title="Edit congregation"
          description="Update meeting times and details for your congregation."
        >
          <CongregationForm
            initial={initial}
            lockName={setupManager}
            canEdit={canEdit}
            busy={busy}
            onSubmit={async (payload) => {
              if (!canEdit) {
                toast.error("You don't have permission to save");
                return;
              }
              setBusy(true);
              try {
                const saved = await saveCongregation({ ...payload, id: cong?.id });
                if (saved) {
                  setCong(saved);
                  setModalOpen(false);
                }
              } finally {
                setBusy(false);
              }
            }}
          />
        </FormModal>
      </SectionShell>
    </>
  );
}
