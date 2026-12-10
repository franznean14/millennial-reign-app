"use client";

import { privateLocalStorage } from "@/lib/offline/identity";
import { useEffect, useMemo, useState, useSyncExternalStore, type ReactElement, useCallback } from "react";
import { FormModal } from "@/components/shared/FormModal";
import { FabMenu } from "@/components/shared/FabMenu";
import { EstablishmentForm } from "@/components/business/EstablishmentForm";
import { ContactForm } from "@/components/business/ContactForm";
import { CallForm } from "@/components/business/CallForm";
import { TodoForm } from "@/components/business/TodoForm";
import { BulkTodoForm, BULK_TODO_TABLET_SHEET_MAX_REM, type BulkTodoTabletBulkSheetTier } from "@/components/business/BulkTodoForm";
import FieldServiceForm from "@/components/fieldservice/FieldServiceForm";
import { EventScheduleFormSheet } from "@/components/congregation/EventScheduleFormSheet";
import { AddUserToCongregationForm } from "@/components/congregation/AddUserToCongregationForm";
import {
  Plus,
  X,
  UserPlus,
  FilePlus2,
  Building2,
  Calendar,
  ListTodo,
  Send,
  Eraser,
  Trash2,
  SquarePen,
} from "lucide-react";
import type { EstablishmentWithDetails, ContactWithDetails } from "@/lib/db/business";
import { getContactPrimaryStatus } from "@/lib/utils/status-hierarchy";
import { useHomeTodoDetailsFabOptional } from "@/components/home/home-todo-details-fab-context";
import { useMediaQuery } from "@/hooks/use-media-query";
import { cn } from "@/lib/utils";
import { studyBibleDarkClasses } from "@/lib/theme/study-bible-dark";
import {
  getFabFormSheetSuppressCount,
  subscribeFabFormSheetSuppress,
} from "@/lib/fab/form-sheet-suppress";

type BusinessTab = "establishments" | "contacts" | "map";
type CongregationTab = "meetings" | "ministry" | "admin";

type BulkTabletDockedFabAction = {
  label: string;
  icon: ReactElement;
  onClick: () => void;
  variant?: "default" | "outline" | "destructive" | "secondary" | "ghost" | "link";
  className?: string;
};

interface UnifiedFabProps {
  currentSection: string;
  userId: string;
  // business
  establishments: EstablishmentWithDetails[];
  contacts: ContactWithDetails[];
  selectedEstablishment: EstablishmentWithDetails | null;
  selectedContact: ContactWithDetails | null;
  selectedArea?: string;
  businessTab: BusinessTab;
  // congregation
  congregationId?: string | null;
  congregationTab: CongregationTab;
  isElder: boolean;
  isAdmin: boolean;
  congregationSelectedContact: ContactWithDetails | null;
}

type FabActionKey =
  | "business-establishment"
  | "business-contact"
  | "business-visit"
  | "business-todo"
  | "business-bulk-todos"
  | "congregation-contact"
  | "congregation-user"
  | "congregation-visit"
  | "congregation-todo"
  | "congregation-schedule"
  | "field-service"
  | "home-edit-todos"
  | null;

export function UnifiedFab({
  currentSection,
  userId,
  establishments,
  contacts,
  selectedEstablishment,
  selectedContact,
  selectedArea,
  businessTab,
  congregationId,
  congregationTab,
  isElder,
  isAdmin,
  congregationSelectedContact
}: UnifiedFabProps) {
  const [openKey, setOpenKey] = useState<FabActionKey>(null);
  const [bulkTodoKind, setBulkTodoKind] = useState<"new" | "edit" | "mixed">("new");
  const homeFabBridge = useHomeTodoDetailsFabOptional();
  const homeDetailsFab =
    homeFabBridge?.callsHistoryFabOverride ?? homeFabBridge?.todoDetailsFabOverride ?? null;
  const homeTodoListFabBridge = homeFabBridge?.homeTodoListFabBridge ?? null;
  const hideHomeFab = currentSection === "home" && !!homeFabBridge?.hideHomeFab;
  const useBusinessLeftSheet =
    !!homeDetailsFab ||
    currentSection === "business" ||
    currentSection.startsWith("business-") ||
    /** Home loads bulk to-dos via {@link open-business-bulk-todos} without fab override; use tablet sheet, not desktop dialog. */
    currentSection === "home";
  const stackBusinessLeftSheetAboveNestedDetails =
    homeDetailsFab?.stackLeftFormAboveNestedDetails ?? (!!selectedEstablishment && !!selectedContact);

  const isTabletUp = useMediaQuery("(min-width: 768px)");
  const [bulkTodoTabletTier, setBulkTodoTabletTier] = useState<BulkTodoTabletBulkSheetTier>(3);
  /** Used for docked FAB layout math only; widths must mirror {@link bulkTabletSheetMaxWidthClass}. */
  const bulkTabletSheetMaxWidthRem =
    bulkTodoTabletTier <= 2 ? (2 / 3) * BULK_TODO_TABLET_SHEET_MAX_REM : BULK_TODO_TABLET_SHEET_MAX_REM;
  /**
   * Tailwind must see full class strings here (no template literals inside `w-[…]`) or production JIT
   * omits the rule; tw-merge then drops {@link DrawerWideRightContent}'s base width → full viewport.
   * Values mirror (⅔)×{@link BULK_TODO_TABLET_SHEET_MAX_REM} vs full max ({@link BULK_TODO_TABLET_SHEET_MAX_REM}).
   */
  const bulkTabletSheetMaxWidthClass =
    bulkTodoTabletTier <= 2 ? "w-[min(100vw,48rem)]" : "w-[min(100vw,72rem)]";
  /** Tier 3 keeps per-lane scroll; tiers 1–2 use the wider (⅔ max) strip with sheet-level scrolling. */
  const bulkTabletUnifiedLaneScrollInSheet = bulkTodoTabletTier <= 2;

  const handleBulkTodoTabletTierChange = useCallback((tier: BulkTodoTabletBulkSheetTier) => {
    setBulkTodoTabletTier(tier);
  }, []);

  useEffect(() => {
    if (openKey === "business-bulk-todos") return;
    const resetTimer = window.setTimeout(() => {
      setBulkTodoTabletTier(3);
    }, 0);
    return () => window.clearTimeout(resetTimer);
  }, [openKey]);

  const getDraftBulkTodoKind = (): "new" | "edit" | "mixed" => {
    try {
      if (typeof window === "undefined") return "new";
      const raw = privateLocalStorage.getItem("business:bulk-todos:draft:v1");
      if (!raw) return "new";
      const parsed = JSON.parse(raw) as { rows?: Array<{ sourceTodoId?: string | null }> };
      const rows = Array.isArray(parsed?.rows) ? parsed.rows : [];
      const hasEdit = rows.some((row) => !!row?.sourceTodoId);
      const hasNew = rows.some((row) => !row?.sourceTodoId);
      if (hasEdit && hasNew) return "mixed";
      if (hasEdit) return "edit";
      return "new";
    } catch {
      return "new";
    }
  };

  useEffect(() => {
    const handleOpenBulkTodos = (event: Event) => {
      const detail = (event as CustomEvent<{ mode?: "create" | "edit" }>).detail;
      if (detail?.mode === "edit") {
        setBulkTodoKind("edit");
      } else {
        setBulkTodoKind(getDraftBulkTodoKind());
      }
      setOpenKey("business-bulk-todos");
    };
    window.addEventListener("open-business-bulk-todos", handleOpenBulkTodos as EventListener);
    return () => {
      window.removeEventListener("open-business-bulk-todos", handleOpenBulkTodos as EventListener);
    };
  }, []);

  const businessEstablishmentId =
    selectedContact?.establishment_id || selectedEstablishment?.id || undefined;
  const isBusinessDetails = !!selectedEstablishment || !!selectedContact;
  const detailsDrawerOpen = isBusinessDetails || !!homeDetailsFab;
  const stackedDetailsDrawerOpen = stackBusinessLeftSheetAboveNestedDetails;
  const stackFormAboveParentSheet = detailsDrawerOpen && !stackedDetailsDrawerOpen;
  const stackFormAboveStackedParentSheet = stackedDetailsDrawerOpen;
  const showExpandableButtons = !!selectedEstablishment && !selectedContact;
  const showEstablishmentForm = !selectedEstablishment && !selectedContact && businessTab === "establishments";
  const showContactForm = !selectedEstablishment && !selectedContact && businessTab === "contacts";
  const showCallForm = !!selectedEstablishment || !!selectedContact;

  const fabEstablishmentsForForms: EstablishmentWithDetails[] | Array<{ id?: string; name: string }> =
    homeDetailsFab?.establishments ?? establishments;
  const fabSelectedEstId = homeDetailsFab?.selectedEstablishmentId ?? businessEstablishmentId;
  const fabContactId = homeDetailsFab?.contactId ?? selectedContact?.id;
  const fabContactName = homeDetailsFab?.contactName ?? selectedContact?.name;
  const fabContactStatus = homeDetailsFab?.contactStatus ?? (selectedContact ? getContactPrimaryStatus(selectedContact) : undefined);
  const fabLockEstablishment = showExpandableButtons || !!homeDetailsFab;

  const closeBusinessFabForm = () => {
    setOpenKey(null);
    void homeDetailsFab?.onAfterSave();
  };

  const canManageCongregation = isElder || isAdmin;
  const isCongregationAdminTab = congregationTab === "admin" && isElder;
  const isCongregationMinistryTab = congregationTab === "ministry";
  const isCongregationDetails = !!congregationSelectedContact;

  const actions = useMemo(() => {
    const items: { key: FabActionKey; label: string; icon: ReactElement; variant?: "default" | "outline" }[] = [];

    if (currentSection === "business" || currentSection.startsWith("business-")) {
      if (showExpandableButtons) {
        items.push(
          { key: "business-visit", label: "New Call", icon: <FilePlus2 className="size-6" /> },
          { key: "business-todo", label: "New To-Do", icon: <ListTodo className="size-6" /> },
          { key: "business-contact", label: "New Contact", icon: <UserPlus className="size-6" /> }
        );
      } else if (showEstablishmentForm) {
        items.push({ key: "business-establishment", label: "New Establishment", icon: <Building2 className="size-6" /> });
        if (isElder) {
          items.push({ key: "business-bulk-todos", label: "New To-Dos", icon: <ListTodo className="size-6" /> });
        }
      } else if (showContactForm) {
        items.push({ key: "business-contact", label: "New Contact", icon: <UserPlus className="size-6" />, variant: "outline" });
      } else if (showCallForm) {
        items.push(
          { key: "business-visit", label: "New Call", icon: <FilePlus2 className="size-6" /> },
          { key: "business-todo", label: "New To-Do", icon: <ListTodo className="size-6" /> }
        );
      }
    }

    if (currentSection === "congregation") {
      if (isCongregationMinistryTab && isCongregationDetails) {
        items.push(
          { key: "congregation-visit", label: "New Call", icon: <FilePlus2 className="size-6" /> },
          { key: "congregation-todo", label: "New To-Do", icon: <ListTodo className="size-6" /> }
        );
      } else if (!canManageCongregation) {
        // Ministry contact details use personal call/to-do actions above; admin creation is elder/admin only.
      } else if (isCongregationAdminTab) {
        items.push({ key: "congregation-schedule", label: "New Schedule", icon: <Calendar className="size-6" /> });
      } else if (isCongregationMinistryTab) {
        items.push({ key: "congregation-contact", label: "Add Contact", icon: <UserPlus className="size-6" /> });
      } else {
        items.push({ key: "congregation-user", label: "Add Publisher", icon: <UserPlus className="size-6" /> });
      }
    }

    if (currentSection === "home") {
      if (homeTodoListFabBridge?.bulkEditPickerOpen) {
        // Picker actions are docked on the FAB (see homeBulkEditPickerDocked).
      } else if (homeTodoListFabBridge?.todoListDrawerOpen) {
        // Home To-Do list drawer owns the FAB — never Field Service or call-detail actions here.
        if (homeTodoListFabBridge.canBulkEditTodos) {
          items.push({
            key: "home-edit-todos",
            label: "Edit To-Dos",
            icon: <SquarePen className="size-6" />,
          });
        }
      } else if (homeDetailsFab) {
        items.push(
          { key: "business-visit", label: "New Call", icon: <FilePlus2 className="size-6" /> },
          { key: "business-todo", label: "New To-Do", icon: <ListTodo className="size-6" /> }
        );
        if (homeDetailsFab.showNewContact) {
          items.push({
            key: "business-contact",
            label: "New Contact",
            icon: <UserPlus className="size-6" />,
          });
        }
      } else {
        items.push({ key: "field-service", label: "Field Service", icon: <FilePlus2 className="size-6" /> });
      }
    }

    return items;
  }, [
    canManageCongregation,
    currentSection,
    homeDetailsFab,
    homeTodoListFabBridge,
    isElder,
    isCongregationAdminTab,
    isCongregationDetails,
    isCongregationMinistryTab,
    showEstablishmentForm,
    showExpandableButtons,
    showContactForm,
    showCallForm
  ]);

  const [bulkSavedEditRowCount, setBulkSavedEditRowCount] = useState(0);

  const readBulkDraftSavedEditCount = (): number => {
    try {
      if (typeof window === "undefined") return 0;
      const raw = privateLocalStorage.getItem("business:bulk-todos:draft:v1");
      if (!raw) return 0;
      const parsed = JSON.parse(raw) as { rows?: Array<{ sourceTodoId?: string | null }> };
      const draftRows = Array.isArray(parsed?.rows) ? parsed.rows : [];
      return draftRows.filter(
        (row) => typeof row?.sourceTodoId === "string" && row.sourceTodoId.length > 0
      ).length;
    } catch {
      return 0;
    }
  };

  useEffect(() => {
    const sync = () => setBulkSavedEditRowCount(readBulkDraftSavedEditCount());
    sync();
    window.addEventListener("business-bulk-todos-draft-saved", sync);
    return () => window.removeEventListener("business-bulk-todos-draft-saved", sync);
  }, []);

  useEffect(() => {
    if (openKey !== "business-bulk-todos") return;
    const syncTimer = window.setTimeout(() => {
      setBulkSavedEditRowCount(readBulkDraftSavedEditCount());
    }, 0);
    return () => window.clearTimeout(syncTimer);
  }, [openKey]);

  const bulkFabDocked = openKey === "business-bulk-todos";
  const homeBulkEditPickerDocked =
    currentSection === "home" && !!homeTodoListFabBridge?.bulkEditPickerOpen;
  const fabDockedForTodoWorkflow = bulkFabDocked || homeBulkEditPickerDocked;
  const bulkFabTabletDocked = fabDockedForTodoWorkflow && isTabletUp;

  const homeBulkEditPickerFabActions = useMemo((): BulkTabletDockedFabAction[] => {
    const count = homeTodoListFabBridge?.selectedBulkEditCount ?? 0;
    return [
      {
        label: "Cancel",
        icon: <X className="size-6" />,
        variant: "outline",
        className: studyBibleDarkClasses.fabMenuSecondary,
        onClick: () => {
          try {
            window.dispatchEvent(new CustomEvent("home-bulk-edit-picker-cancel"));
          } catch {
            /* ignore */
          }
        },
      },
      {
        label: `Load Selected (${count})`,
        icon: <Send className="size-6" />,
        className: studyBibleDarkClasses.fabMenuPrimary,
        onClick: () => {
          if (count === 0) return;
          try {
            window.dispatchEvent(new CustomEvent("home-bulk-edit-picker-load"));
          } catch {
            /* ignore */
          }
        },
      },
    ];
  }, [homeTodoListFabBridge?.selectedBulkEditCount]);

  const bulkFabDockedActions = useMemo((): BulkTabletDockedFabAction[] => {
    const items: BulkTabletDockedFabAction[] = [
      {
        label: "Add Another To-Do",
        icon: <Plus className="size-6" />,
        onClick: () => {
          try {
            window.dispatchEvent(new CustomEvent("business-bulk-todos-open-target-picker"));
          } catch {
            /* ignore */
          }
        },
      },
      {
        label: "Submit Ready To-Dos",
        icon: <Send className="size-6" />,
        onClick: () => {
          try {
            window.dispatchEvent(new CustomEvent("business-bulk-todos-submit-ready"));
          } catch {
            /* ignore */
          }
        },
      },
      {
        label: "Clear",
        icon: <Eraser className="size-6" />,
        onClick: () => {
          try {
            window.dispatchEvent(new CustomEvent("business-bulk-todos-request-clear"));
          } catch {
            /* ignore */
          }
        },
        className: studyBibleDarkClasses.fabMenuClear,
      },
    ];
    if (bulkSavedEditRowCount > 0) {
      items.push({
        label: "Delete All",
        variant: "destructive",
        icon: <Trash2 className="size-6" />,
        onClick: () => {
          try {
            window.dispatchEvent(new CustomEvent("business-bulk-todos-request-delete-all-saved"));
          } catch {
            /* ignore */
          }
        },
      });
    }
    return items;
  }, [bulkSavedEditRowCount]);

  const fabMenuActions = fabDockedForTodoWorkflow ? [] : actions;
  const fabSuppressedForFormSheet =
    useSyncExternalStore(subscribeFabFormSheetSuppress, getFabFormSheetSuppressCount, () => 0) > 0;

  useEffect(() => {
    if (typeof document === "undefined") return;
    const fabRoot = document.getElementById("fab-root");
    if (!fabRoot) return;

    const PREV_Z = "homeFabPrevZIndex";
    const isHome = currentSection === "home";
    const homeTodoListDrawerOpen = !!homeTodoListFabBridge?.todoListDrawerOpen;
    const fabFormSheetOpen =
      openKey != null && openKey !== "business-bulk-todos";
    const shouldElevateFab =
      homeBulkEditPickerDocked ||
      openKey === "business-bulk-todos" ||
      homeTodoListDrawerOpen ||
      (detailsDrawerOpen && !fabFormSheetOpen);
    /** Non–details home sheets (Calls list, filters, etc.) sit above the FAB; details deets keep FAB on top. */
    const shouldLowerFab =
      isHome && !shouldElevateFab && !!homeFabBridge?.homeBlockingDrawerOpen;

    if (shouldElevateFab) {
      if (fabRoot.dataset[PREV_Z]) {
        fabRoot.style.zIndex = fabRoot.dataset[PREV_Z] || "";
        delete fabRoot.dataset[PREV_Z];
      }
    } else if (shouldLowerFab) {
      if (!fabRoot.dataset[PREV_Z]) {
        fabRoot.dataset[PREV_Z] = fabRoot.style.zIndex || "";
        fabRoot.style.zIndex = "40";
      }
    } else if (fabRoot.dataset[PREV_Z]) {
      fabRoot.style.zIndex = fabRoot.dataset[PREV_Z] || "";
      delete fabRoot.dataset[PREV_Z];
    }

    return () => {
      if (fabRoot.dataset[PREV_Z]) {
        fabRoot.style.zIndex = fabRoot.dataset[PREV_Z] || "";
        delete fabRoot.dataset[PREV_Z];
      }
    };
  }, [
    currentSection,
    detailsDrawerOpen,
    homeBulkEditPickerDocked,
    homeFabBridge?.homeBlockingDrawerOpen,
    homeTodoListFabBridge?.todoListDrawerOpen,
    openKey,
  ]);

  if (hideHomeFab || (!fabDockedForTodoWorkflow && fabMenuActions.length === 0)) return null;

  const mainIcon = fabMenuActions.length === 1 ? fabMenuActions[0].icon : <Plus className="size-6" />;
  const mainIconOpen = fabMenuActions.length === 1 ? fabMenuActions[0].icon : <X className="size-6" />;

  const tabletDockedActions = homeBulkEditPickerDocked
    ? homeBulkEditPickerFabActions
    : bulkFabDocked
      ? bulkFabDockedActions
      : undefined;

  return (
    <>
      {!fabSuppressedForFormSheet ? (
      <FabMenu
        label={
          homeBulkEditPickerDocked
            ? "Edit to-do picker"
            : bulkFabDocked
              ? "Bulk to-do actions"
              : "Actions"
        }
        tabletDockedToBulkTodoSheet={fabDockedForTodoWorkflow}
        bulkTodoSheetDockedLayout={isTabletUp ? "tablet" : "mobile"}
        tabletDockedActions={tabletDockedActions}
        mainIcon={mainIcon}
        mainIconOpen={mainIconOpen}
        mainClassName={cn(
          "md:h-[4.75rem] md:w-[4.75rem] md:[&_svg]:h-8 md:[&_svg]:w-8",
          !bulkFabTabletDocked &&
            "md:!bottom-[calc(max(env(safe-area-inset-bottom),0px)+28px)]",
          "md:transition-[left,transform] md:duration-300 md:ease-[cubic-bezier(0.34,1.2,0.64,1)]",
          bulkFabTabletDocked ? "" : "md:!left-1/2 md:!-translate-x-1/2 md:!z-[100010] md:!right-auto"
        )}
        actionOffsetStart={112}
        actionOffsetStep={56}
        actionClassName="md:!left-1/2 md:!right-auto md:[--fab-action-x:-50%] md:[--fab-action-offset-step:0px] md:[--fab-action-closed-y:72px]"
        tabletDockedSheetMaxWidthRem={
          homeBulkEditPickerDocked ? 36 : bulkTabletSheetMaxWidthRem
        }
        actions={fabMenuActions.map((action) => ({
          label: action.label,
          icon: action.icon,
          variant: action.variant,
          onClick: () => {
            if (action.key === "home-edit-todos") {
              try {
                window.dispatchEvent(new CustomEvent("home-todo-open-bulk-edit-picker"));
              } catch {
                /* ignore */
              }
              return;
            }
            if (action.key === "business-bulk-todos") {
              setBulkTodoKind(getDraftBulkTodoKind());
            }
            setOpenKey(action.key);
          }
        }))}
      />
      ) : null}

      <FormModal
        open={openKey === "business-establishment"}
        onOpenChange={(open) => setOpenKey(open ? "business-establishment" : null)}
        title="New Establishment"
        description="Add a business establishment."
        headerClassName={useBusinessLeftSheet ? undefined : "text-center"}
        desktopPresentation={useBusinessLeftSheet ? "left-sheet" : "auto"}
        leftSheetStackAboveNestedRight={stackBusinessLeftSheetAboveNestedDetails}
        stackAboveParentSheet={stackFormAboveParentSheet}
        stackAboveStackedParentSheet={stackFormAboveStackedParentSheet}
      >
        <EstablishmentForm
          onSaved={() => setOpenKey(null)}
          selectedArea={selectedArea}
        />
      </FormModal>

      <FormModal
        open={openKey === "business-contact"}
        onOpenChange={(open) => setOpenKey(open ? "business-contact" : null)}
        title="New Contact"
        headerClassName={useBusinessLeftSheet ? undefined : "text-center"}
        desktopPresentation={useBusinessLeftSheet ? "left-sheet" : "auto"}
        leftSheetStackAboveNestedRight={stackBusinessLeftSheetAboveNestedDetails}
        stackAboveParentSheet={stackFormAboveParentSheet}
        stackAboveStackedParentSheet={stackFormAboveStackedParentSheet}
      >
        <ContactForm
          establishments={fabEstablishmentsForForms}
          selectedEstablishmentId={fabSelectedEstId}
          onSaved={closeBusinessFabForm}
          disableEstablishmentSelect={fabLockEstablishment}
        />
      </FormModal>

      <FormModal
        open={openKey === "business-visit"}
        onOpenChange={(open) => setOpenKey(open ? "business-visit" : null)}
        title="New Call"
        headerClassName={useBusinessLeftSheet ? undefined : "text-center"}
        desktopPresentation={useBusinessLeftSheet ? "left-sheet" : "auto"}
        leftSheetStackAboveNestedRight={stackBusinessLeftSheetAboveNestedDetails}
        stackAboveParentSheet={stackFormAboveParentSheet}
        stackAboveStackedParentSheet={stackFormAboveStackedParentSheet}
      >
        <CallForm
          establishments={fabEstablishmentsForForms as EstablishmentWithDetails[]}
          selectedEstablishmentId={fabSelectedEstId}
          contactId={fabContactId}
          contactName={fabContactName}
          contactStatus={fabContactStatus}
          onSaved={closeBusinessFabForm}
          disableEstablishmentSelect={fabLockEstablishment}
        />
      </FormModal>

      <FormModal
        open={openKey === "business-todo"}
        onOpenChange={(open) => setOpenKey(open ? "business-todo" : null)}
        title="New To-Do"
        headerClassName={useBusinessLeftSheet ? undefined : "text-center"}
        desktopPresentation={useBusinessLeftSheet ? "left-sheet" : "auto"}
        leftSheetStackAboveNestedRight={stackBusinessLeftSheetAboveNestedDetails}
        stackAboveParentSheet={stackFormAboveParentSheet}
        stackAboveStackedParentSheet={stackFormAboveStackedParentSheet}
        className="w-[min(100vw,48rem)] md:max-h-[100lvh]"
      >
        <TodoForm
          establishments={fabEstablishmentsForForms as Array<{ id?: string; name: string }>}
          selectedEstablishmentId={fabSelectedEstId}
          contactId={fabContactId}
          contactName={fabContactName}
          onSaved={closeBusinessFabForm}
          disableEstablishmentSelect={fabLockEstablishment}
        />
      </FormModal>

      <FormModal
        open={openKey === "business-bulk-todos"}
        onOpenChange={(open) => {
          setOpenKey(open ? "business-bulk-todos" : null);
        }}
        title={
          bulkTodoKind === "mixed"
            ? "Edit and New To-Dos"
            : bulkTodoKind === "edit"
              ? "Edit To-Dos"
              : "New To-Dos"
        }
        description={
          bulkTodoKind === "mixed"
            ? "Edit existing and create new to-dos in one submission."
            : bulkTodoKind === "edit"
              ? "Edit selected to-dos in one submission."
              : undefined
        }
        headerClassName={useBusinessLeftSheet ? undefined : "text-center"}
        desktopPresentation={useBusinessLeftSheet ? "right-sheet" : "auto"}
        className={cn(bulkTabletSheetMaxWidthClass, "md:max-h-[100lvh]")}
        drawerContentClassName="border-border dark:border-[#1c1921]"
        sheetBodyScrollClassName={
          bulkTabletUnifiedLaneScrollInSheet
            ? "md:flex md:flex-col md:min-h-0"
            : "md:overflow-hidden md:flex md:flex-col md:min-h-0"
        }
        bodyClassName={cn(
          "md:flex-1 md:min-h-0 md:flex md:flex-col md:pb-2",
          bulkTabletUnifiedLaneScrollInSheet ? "md:overflow-visible" : "md:overflow-hidden"
        )}
        skipFabRootInert={openKey === "business-bulk-todos"}
      >
        <BulkTodoForm
          establishments={establishments}
          contacts={contacts}
          publisherUserId={userId}
          onTabletBulkSheetTierChange={handleBulkTodoTabletTierChange}
          onDraftKindChange={setBulkTodoKind}
          onSaved={() => {
            setOpenKey(null);
            setBulkTodoKind("new");
          }}
        />
      </FormModal>

      <FormModal
        open={openKey === "congregation-contact"}
        onOpenChange={(open) => setOpenKey(open ? "congregation-contact" : null)}
        title="New Contact"
        description="Add a personal contact with location"
        desktopPresentation="left-sheet"
        className="md:max-h-[100lvh]"
        headerClassName="text-center"
        drawerContentClassName="!mt-10 min-h-[72dvh] max-h-[calc(100dvh-4px)]"
        bodyClassName="max-md:pb-[calc(max(env(safe-area-inset-bottom),0px)+112px)]"
      >
        <ContactForm
          establishments={[]}
          onSaved={() => setOpenKey(null)}
          context="congregation"
          publisherId={userId}
        />
      </FormModal>

      <FormModal
        open={openKey === "congregation-user"}
        onOpenChange={(open) => setOpenKey(open ? "congregation-user" : null)}
        title="Add Publisher"
        description="Add a user to this congregation."
        desktopPresentation="left-sheet"
        className="md:max-h-[100lvh]"
        headerClassName="text-center"
        drawerContentClassName="!mt-10 min-h-[72dvh] max-h-[calc(100dvh-4px)]"
        bodyClassName="max-md:pb-[calc(max(env(safe-area-inset-bottom),0px)+112px)]"
      >
        {congregationId ? (
          <AddUserToCongregationForm
            congregationId={congregationId}
            onUserAdded={() => {
              try {
                window.dispatchEvent(new CustomEvent("congregation-refresh"));
              } catch {}
              setOpenKey(null);
            }}
            onClose={() => setOpenKey(null)}
          />
        ) : null}
      </FormModal>

      <FormModal
        open={openKey === "congregation-visit"}
        onOpenChange={(open) => setOpenKey(open ? "congregation-visit" : null)}
        title="New Call"
        headerClassName="text-center"
        stackAboveStackedParentSheet
      >
        <CallForm
          establishments={[]}
          selectedEstablishmentId="none"
          disableEstablishmentSelect
          contactId={congregationSelectedContact?.id}
          contactName={congregationSelectedContact?.name}
          contactStatus={congregationSelectedContact ? getContactPrimaryStatus(congregationSelectedContact) : undefined}
          onSaved={() => setOpenKey(null)}
        />
      </FormModal>

      <FormModal
        open={openKey === "congregation-todo"}
        onOpenChange={(open) => setOpenKey(open ? "congregation-todo" : null)}
        title="New To-Do"
        headerClassName="text-center"
        stackAboveStackedParentSheet
        className="w-[min(100vw,48rem)] md:max-h-[100lvh]"
      >
        <TodoForm
          establishments={[]}
          selectedEstablishmentId="none"
          disableEstablishmentSelect
          contactId={congregationSelectedContact?.id}
          contactName={congregationSelectedContact?.name}
          onSaved={() => setOpenKey(null)}
        />
      </FormModal>

      {congregationId ? (
        <EventScheduleFormSheet
          open={openKey === "congregation-schedule"}
          onOpenChange={(open) => setOpenKey(open ? "congregation-schedule" : null)}
          congregationId={congregationId}
          initialData={null}
          onSaved={() => {
            try {
              window.dispatchEvent(new CustomEvent("event-schedule-refresh"));
            } catch {}
            setOpenKey(null);
          }}
        />
      ) : null}

      <FormModal
        open={openKey === "field-service"}
        onOpenChange={(open) => setOpenKey(open ? "field-service" : null)}
        title=""
        drawerFitContent
        headerClassName="sr-only !m-0 !h-0 overflow-hidden !p-0"
        bodyClassName="px-0 pt-0 pb-[calc(max(env(safe-area-inset-bottom),0px)+80px)]"
      >
        <FieldServiceForm
          userId={userId}
          onClose={() => setOpenKey(null)}
          isOpen={openKey === "field-service"}
        />
      </FormModal>
    </>
  );
}
