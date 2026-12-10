"use client";

import { privateLocalStorage } from "@/lib/offline/identity";
import { useState, useEffect, useRef } from "react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Textarea } from "@/components/ui/textarea";
import { Label } from "@/components/ui/label";
import { Badge } from "@/components/ui/badge";
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from "@/components/ui/select";
import {
  DropdownMenu,
  DropdownMenuTrigger,
  DropdownMenuContent,
  DropdownMenuLabel,
  DropdownMenuSeparator,
  DropdownMenuCheckboxItem
} from "@/components/ui/dropdown-menu";
import { Crosshair, ChevronDown } from "lucide-react";
import { toast } from "@/components/ui/sonner";
import { upsertEstablishment, getUniqueAreas, getUniqueFloors, findEstablishmentDuplicates } from "@/lib/db/business";
import { businessEventBus } from "@/lib/events/business-events";
import { useMobile } from "@/lib/hooks/use-mobile";
import { Popover, PopoverContent, PopoverTrigger } from "@/components/ui/popover";
import {
  getStatusTextColor,
  normalizeEstablishmentStatusesForForm,
  toggleEstablishmentStatusForForm,
} from "@/lib/utils/status-hierarchy";
import { cn } from "@/lib/utils";
import { sidebarFormClasses } from "@/components/business/sidebar-form-styles";

// Determine whether a draft object has any meaningful data
function isNonEmptyDraft(d: any | null | undefined): boolean {
  if (!d) return false;
  const hasText = (v?: string | null) => typeof v === "string" && v.trim().length > 0;
  const hasNum = (v?: number | null) => typeof v === "number" && !Number.isNaN(v);
  const hasArray = (v?: any[]) => Array.isArray(v) && v.length > 0;
  return (
    hasText(d.name) ||
    hasText(d.description) ||
    hasText(d.area) ||
    hasNum(d.lat) ||
    hasNum(d.lng) ||
    hasText(d.floor) ||
    hasArray(d.statuses) ||
    hasText(d.note) ||
    hasText(d.gps)
  );
}

interface EstablishmentFormProps {
  onSaved: (newEstablishment?: any) => void;
  onDelete?: () => Promise<void> | void;
  onArchive?: () => Promise<void> | void;
  selectedArea?: string;
  initialData?: any;
  isEditing?: boolean;
  // Optional external draft from parent/global state (session-scoped persistence)
  draft?: {
    name?: string;
    description?: string | null;
    area?: string | null;
    lat?: number | null;
    lng?: number | null;
    floor?: string | null;
    statuses?: string[];
    note?: string | null;
    gps?: string | null;
  } | null;
  onDraftChange?: (draft: any) => void;
}

const ESTABLISHMENT_STATUS_OPTIONS: { value: string; label: string }[] = [
  // Positive to negative ordering
  { value: "for_scouting", label: "For Scouting" },
  { value: "for_follow_up", label: "For Follow Up" },
  { value: "accepted_rack", label: "Rack Accepted" },
  { value: "for_replenishment", label: "For Replenishment" },
  { value: "has_bible_studies", label: "Has Bible Studies" },
  { value: "declined_rack", label: "Rack Declined" },
  { value: "rack_pulled_out", label: "Rack Pulled Out" },
  { value: "closed", label: "Closed" },
  { value: "on_hold", label: "On Hold" },
  { value: "inappropriate", label: "Inappropriate" }
];

const getEstablishmentStatusLabel = (value: string): string => {
  return ESTABLISHMENT_STATUS_OPTIONS.find((o) => o.value === value)?.label ?? value;
};

export function EstablishmentForm({ onSaved, onDelete, onArchive, selectedArea, initialData, isEditing = false, draft: externalDraft, onDraftChange }: EstablishmentFormProps) {
  // Persist drafts only for new establishments. Edit forms must reflect the latest server/detail data.
  const draftKey = `draft:establishment:new${selectedArea ? `:${selectedArea}` : ""}`;
  const draftAppliedRef = useRef(false);
  const isMobile = useMobile();

  const [name, setName] = useState(initialData?.name || "");
  const [description, setDescription] = useState(initialData?.description || "");
  const [area, setArea] = useState(initialData?.area || selectedArea || "");
  const [lat, setLat] = useState<number | null>(initialData?.lat || null);
  const [lng, setLng] = useState<number | null>(initialData?.lng || null);
  const [floor, setFloor] = useState(initialData?.floor || "Ground Floor");
  const [status, setStatus] = useState<string[]>(() =>
    normalizeEstablishmentStatusesForForm(
      initialData?.statuses ?? (isEditing ? [] : ["for_scouting"])
    )
  );
  const [statusDropdownOpen, setStatusDropdownOpen] = useState(false);
  const [note, setNote] = useState(initialData?.note || "");
  const [gps, setGps] = useState<string>(initialData?.lat && initialData?.lng ? `${initialData.lat}, ${initialData.lng}` : "");
  const [areas, setAreas] = useState<string[]>([]);
  const [floors, setFloors] = useState<string[]>([]);
  const [showAreaInput, setShowAreaInput] = useState(false);
  const [showFloorInput, setShowFloorInput] = useState(false);
  const [saving, setSaving] = useState(false);
  const [dupCandidates, setDupCandidates] = useState<any[]>([]);
  const [gpsLoading, setGpsLoading] = useState(false);
  const [confirmOpen, setConfirmOpen] = useState(false);
  const [archiveConfirmOpen, setArchiveConfirmOpen] = useState(false);
  const [deleting, setDeleting] = useState(false);
  const [archiving, setArchiving] = useState(false);
  // Prevent emitting/saving empty draft before initial load completes
  const loadCompleteRef = useRef(false);
  const latestDraftRef = useRef<any>(null);

  useEffect(() => {
    if (!isEditing || !initialData) return;
    loadCompleteRef.current = false;
    setName(initialData.name || "");
    setDescription(initialData.description || "");
    setArea(initialData.area || selectedArea || "");
    setLat(initialData.lat ?? null);
    setLng(initialData.lng ?? null);
    setFloor(initialData.floor || "Ground Floor");
    setStatus(normalizeEstablishmentStatusesForForm(initialData.statuses ?? []));
    setNote(initialData.note || "");
    setGps(initialData.lat != null && initialData.lng != null ? `${initialData.lat}, ${initialData.lng}` : "");
    setShowAreaInput(false);
    setShowFloorInput(false);
    draftAppliedRef.current = false;
    latestDraftRef.current = null;
    try {
      if (typeof window !== "undefined" && initialData.id) {
        privateLocalStorage.removeItem(`draft:establishment:edit:${initialData.id}`);
      }
    } catch {}
    loadCompleteRef.current = true;
  }, [
    isEditing,
    initialData?.id,
    initialData?.name,
    initialData?.description,
    initialData?.area,
    initialData?.lat,
    initialData?.lng,
    initialData?.floor,
    initialData?.note,
    initialData?.statuses,
    selectedArea,
  ]);

  useEffect(() => {
    let active = true;
    (async () => {
      setAreas(await getUniqueAreas());
      setFloors(await getUniqueFloors());
      if (isEditing) {
        loadCompleteRef.current = true;
        return;
      }
      // Prefill from active business filters if available (localStorage)
      try {
        if (typeof window !== "undefined") {
          const raw = privateLocalStorage.getItem("business:filters:establishments");
          if (raw) {
            const filters = JSON.parse(raw) as any;
            if (!draftAppliedRef.current) {
              if (!area && Array.isArray(filters.areas) && filters.areas.length > 0) {
                setArea(filters.areas[0]);
              }
              if (Array.isArray(filters.statuses) && filters.statuses.length > 0 && (!status || status.length === 0)) {
                setStatus(normalizeEstablishmentStatusesForForm([...filters.statuses]));
              }
            }
          }
        }
      } catch {}
      // Load any existing draft (if present) - only apply non-empty fields to avoid wiping prefill
      try {
        let persisted: any = null;
        if (typeof window !== "undefined") {
          const rawDraft = privateLocalStorage.getItem(draftKey);
          if (rawDraft) persisted = JSON.parse(rawDraft);
        }
        const draft = isNonEmptyDraft(externalDraft) ? externalDraft : persisted;
        if (draft && active) {
          draftAppliedRef.current = true;
          if (typeof draft.name === "string" && draft.name.trim().length > 0) setName(draft.name);
          if (typeof draft.description === "string") setDescription(draft.description);
          if (typeof draft.area === "string" && draft.area.trim().length > 0) setArea(draft.area);
          if (typeof draft.lat === "number") setLat(draft.lat);
          if (typeof draft.lng === "number") setLng(draft.lng);
          if (typeof draft.floor === "string") setFloor(draft.floor);
          if (Array.isArray(draft.statuses) && draft.statuses.length > 0) {
            setStatus(normalizeEstablishmentStatusesForForm(draft.statuses));
          }
          if (typeof draft.note === "string") setNote(draft.note);
          if (typeof draft.gps === "string") setGps(draft.gps);
        }
      } catch {}
      // Mark initial load complete so subsequent changes can emit and persist
      loadCompleteRef.current = true;
    })();
    return () => { active = false };
    // Re-load draft when the key changes (e.g., switching from new to edit or selectedArea changes)
  }, [draftKey, externalDraft, isEditing]);

  // Update area when selectedArea prop changes (but do not override explicit user input)
  useEffect(() => {
    if (selectedArea && !area) {
      setArea(selectedArea);
    }
  }, [selectedArea]);

  // Keep the latest draft in a ref and persist with debounce
  useEffect(() => {
    latestDraftRef.current = { name, description, area, lat, lng, floor, statuses: status, note, gps };
    if (isEditing) return;
    // Do not emit/persist until initial load completes to avoid overwriting persisted data with empties
    if (!loadCompleteRef.current) return;
    if (onDraftChange) onDraftChange(latestDraftRef.current);
    const id = setTimeout(() => {
      // Only persist non-empty drafts to avoid clearing prefills
      if (isNonEmptyDraft(latestDraftRef.current) && typeof window !== "undefined") {
        try {
          privateLocalStorage.setItem(draftKey, JSON.stringify(latestDraftRef.current));
        } catch {}
      }
    }, 150);
    return () => clearTimeout(id);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [name, description, area, lat, lng, floor, status, note, gps, isEditing]);

  // Proactive duplicate detection as the user types (prefix match) - only for NEW establishments
  useEffect(() => {
    if (isEditing) {
      setDupCandidates([]);
      return;
    }
    const id = setTimeout(async () => {
      try {
        if (name && name.trim().length >= 2) {
          const results = await findEstablishmentDuplicates(name.trim(), area || null, false);
          setDupCandidates(results);
        } else {
          setDupCandidates([]);
        }
      } catch {
        setDupCandidates([]);
      }
    }, 250);
    return () => clearTimeout(id);
  }, [name, area, isEditing]);

  // Flush draft immediately on unmount to avoid losing the latest edits when closing the modal quickly
  useEffect(() => {
    return () => {
      if (isEditing) return;
      if (latestDraftRef.current && typeof window !== "undefined") {
        try {
          privateLocalStorage.setItem(draftKey, JSON.stringify(latestDraftRef.current));
        } catch {}
      }
    };
  }, [draftKey]);

  const getCurrentLocation = async () => {
    if (!navigator?.geolocation) {
      toast.error("Geolocation is not supported by this browser");
      return;
    }

    // Check if we're in a secure context
    if (!window.isSecureContext) {
      toast.error("Location access requires HTTPS. Please use a secure connection.");
      return;
    }

    // Check current permission state
    try {
      const permission = await navigator.permissions.query({ name: 'geolocation' });
      if (permission.state === 'denied') {
        toast.error("Location access is blocked. Please enable location permissions in your browser settings.");
        return;
      }
    } catch (e) {
      // Permissions API not supported, continue anyway
      console.log("Permissions API not supported, proceeding with geolocation request");
    }
    
    setGpsLoading(true);
    navigator.geolocation.getCurrentPosition(
      (position) => {
        const coords = { 
          lat: position.coords.latitude, 
          lng: position.coords.longitude 
        };
        setLat(coords.lat);
        setLng(coords.lng);
        setGps(`${coords.lat.toFixed(6)}, ${coords.lng.toFixed(6)}`);
        setGpsLoading(false);
        toast.success("Location obtained successfully");
      },
      (error) => {
        setGpsLoading(false);
        let errorMessage = "Failed to get location";
        switch (error.code) {
          case error.PERMISSION_DENIED:
            errorMessage = "Location access denied. Please check your browser settings and allow location access for this site.";
            break;
          case error.POSITION_UNAVAILABLE:
            errorMessage = "Location information unavailable. Please check your device's location settings.";
            break;
          case error.TIMEOUT:
            errorMessage = "Location request timed out. Please try again.";
            break;
          default:
            errorMessage = `Location error: ${error.message}`;
        }
        toast.error(errorMessage);
        console.error("Geolocation error:", error);
      },
      {
        enableHighAccuracy: true,
        timeout: 15000,
        maximumAge: 60000 // 1 minute
      }
    );
  };

  const parseGps = (input: string): { lat: number; lng: number } | null => {
    const nums = (input || "").trim().replace(/,/g, " ").split(/\s+/).filter(Boolean).map((s) => Number(s));
    if (nums.length < 2 || nums.some((n) => Number.isNaN(n))) return null;
    const a = nums[0];
    const b = nums[1];
    const inLat = (v: number) => v >= -90 && v <= 90;
    const inLng = (v: number) => v >= -180 && v <= 180;
    // Prefer a as lat when valid
    if (inLat(a) && inLng(b)) return { lat: a, lng: b };
    // If a can't be lat but can be lng, and b can be lat -> reversed
    if (!inLat(a) && inLng(a) && inLat(b)) return { lat: b, lng: a };
    // If both could be lat (ambiguous), assume a=lat, b=lng
    if (inLat(a) && inLat(b)) return { lat: a, lng: b };
    return null;
  };

  const defaultFloors = ["Ground Floor", "2nd Floor", "3rd Floor"];

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    setSaving(true);
    
    try {
      const statusesPayload = normalizeEstablishmentStatusesForForm(
        status.length > 0 ? status : ["for_scouting"]
      );
      const establishmentData = { 
        name, 
        description: description||null, 
        area: area||null, 
        lat, 
        lng, 
        floor: floor||null, 
        statuses: statusesPayload,
        note: note||null 
      };

      let result;
      if (isEditing && initialData?.id) {
        // Update existing establishment
        result = await upsertEstablishment({ 
          id: initialData.id,
          ...establishmentData
        });
      } else {
        // Create new establishment
        result = await upsertEstablishment(establishmentData);
      }
      
      if (result) {
        toast.success(isEditing ? "Establishment updated successfully!" : "Establishment saved successfully!");
        onSaved(result);
        // Clear draft after successful save (localStorage) and invalidate establishments cache (left in IndexedDB)
        try { 
          if (typeof window !== "undefined") {
            privateLocalStorage.removeItem(draftKey);
          }
        } catch {}
        // For new entries, reset the form and reapply active filters prefill (from localStorage)
        if (!isEditing) {
          setName("");
          setDescription("");
          setArea("");
          setLat(null);
          setLng(null);
          setFloor("");
          setStatus([]);
          setNote("");
          setGps("");
          draftAppliedRef.current = false;
          try {
            if (typeof window !== "undefined") {
              const raw = privateLocalStorage.getItem("business:filters:establishments");
              if (raw) {
                const filters = JSON.parse(raw) as any;
                if (Array.isArray(filters.areas) && filters.areas.length > 0) {
                  setArea(filters.areas[0]);
                }
                if (Array.isArray(filters.statuses) && filters.statuses.length > 0) {
                  setStatus(normalizeEstablishmentStatusesForForm([...filters.statuses]));
                }
              }
            }
          } catch {
            // ignore
          }
        }
        // Emit event for live update
        if (isEditing) {
          businessEventBus.emit('establishment-updated', result);
        } else {
          businessEventBus.emit('establishment-added', result);
        }
      } else {
        toast.error(isEditing ? "Failed to update establishment" : "Failed to save establishment");
      }
    } catch (error) {
      toast.error(isEditing ? "Error updating establishment" : "Error saving establishment");
      console.error('Error saving establishment:', error);
    } finally {
      setSaving(false);
    }
  };

  return (
    <form className={cn("grid gap-3 pb-4", sidebarFormClasses.form)} onSubmit={handleSubmit}>
      <div className="grid gap-1">
        <Label className={sidebarFormClasses.label}>Name</Label>
        <Input className={sidebarFormClasses.input} value={name} onChange={e=>setName(e.target.value)} required />
        {dupCandidates.length > 0 && (
          <div className="mt-1 text-xs text-orange-400">
            Possible duplicates in this area:
            <ul className="list-disc ml-4 mt-1 space-y-0.5">
              {dupCandidates.map((d) => (
                <li key={d.id}>{d.name}{d.area ? ` – ${d.area}` : ""}</li>
              ))}
            </ul>
          </div>
        )}
      </div>
      
      <div className="grid gap-1">
        <Label className={sidebarFormClasses.label}>Description</Label>
        <Textarea 
          className={sidebarFormClasses.textarea}
          value={description} 
          onChange={e=>setDescription(e.target.value)} 
          placeholder="Brief description of the establishment"
        />
      </div>
      
      <div className="grid gap-1">
        <Label className={sidebarFormClasses.label}>Area</Label>
        {showAreaInput ? (
          <div className="flex gap-2">
            <Input 
              className={cn("flex-1", sidebarFormClasses.input)}
              value={area} 
              onChange={e=>setArea(e.target.value)}
              placeholder="Enter area name"
            />
            <Button 
              type="button" 
              variant="outline" 
              className={sidebarFormClasses.button}
              onClick={() => setShowAreaInput(false)}
            >
              Cancel
            </Button>
          </div>
        ) : (
          <Select
            value={area}
            onValueChange={(value) => {
              if (value === "__custom__") {
                setShowAreaInput(true);
                setArea("");
              } else {
                setArea(value);
              }
            }}
          >
            <SelectTrigger className={cn("h-10 text-sm", sidebarFormClasses.selectTrigger)}>
              <SelectValue placeholder="Select area or add new" />
            </SelectTrigger>
            <SelectContent className={cn("max-h-64 text-sm", sidebarFormClasses.selectContent)}>
              {areas.map((a) => (
                <SelectItem
                  key={a}
                  value={a}
                  className="py-2.5 text-sm"
                >
                  {a}
                </SelectItem>
              ))}
              <SelectItem value="__custom__" className="py-2.5 text-sm">
                + Add new area
              </SelectItem>
            </SelectContent>
          </Select>
        )}
      </div>

      <div className="grid gap-1">
        <Label className={sidebarFormClasses.label}>Status</Label>
        <DropdownMenu open={statusDropdownOpen} onOpenChange={setStatusDropdownOpen}>
          <DropdownMenuTrigger asChild>
            <Button
              variant="outline"
              className={cn("h-9 w-full justify-between px-3 text-sm", sidebarFormClasses.button)}
            >
              <div className="flex items-center justify-between w-full gap-2">
                <div className="flex flex-wrap gap-1 items-center flex-1 min-w-0">
                  {(status.length ? status : ["for_scouting"]).map((s) => (
                    <Badge
                      key={s}
                      variant="outline"
                      className={cn(
                        "h-6 px-2 py-0 text-xs font-medium flex items-center gap-1",
                        getStatusTextColor(s)
                      )}
                    >
                      <span className="truncate max-w-[8rem]">
                        {getEstablishmentStatusLabel(s)}
                      </span>
                      {status.includes(s) && (
                        <span
                          role="button"
                          tabIndex={-1}
                          onPointerDown={(e) => {
                            // Prevent Radix DropdownMenuTrigger from opening on this control
                            e.preventDefault();
                            e.stopPropagation();
                          }}
                          onClick={(e) => {
                            e.stopPropagation();
                            setStatus((prev) => prev.filter((value) => value !== s));
                          }}
                          className="ml-1 inline-flex items-center justify-center rounded-full px-1 text-[10px] leading-none hover:bg-background/40"
                          aria-label={`Remove ${getEstablishmentStatusLabel(s)}`}
                        >
                          ×
                        </span>
                      )}
                    </Badge>
                  ))}
                </div>
                <ChevronDown className="h-4 w-4 shrink-0 text-muted-foreground" />
              </div>
            </Button>
          </DropdownMenuTrigger>
          <DropdownMenuContent className={cn("max-h-[320px] w-64 overflow-y-auto text-sm", sidebarFormClasses.popover)}>
            <DropdownMenuLabel className="text-xs text-muted-foreground">
              Tap to toggle establishment statuses
            </DropdownMenuLabel>
            <DropdownMenuSeparator />
            {ESTABLISHMENT_STATUS_OPTIONS.map((statusOption) => {
              const textColor =
                getStatusTextColor(statusOption.value)
                  .split(" ")
                  .find((c) => c.startsWith("text-")) ?? "";
              const isActive = status.includes(statusOption.value);
              return (
                <DropdownMenuCheckboxItem
                  key={statusOption.value}
                  checked={isActive}
                  onCheckedChange={(checked) => {
                    setStatus((prev) =>
                      toggleEstablishmentStatusForForm(prev, statusOption.value, !!checked)
                    );
                  }}
                  onSelect={(e) => e.preventDefault()}
                  className={cn(
                    "flex items-center justify-between gap-2 py-2.5 text-sm",
                    textColor
                  )}
                >
                  <span>{statusOption.label}</span>
                  {isActive && (
                    <span className="ml-2 inline-flex h-5 items-center rounded-full bg-primary/10 px-2 text-[10px] uppercase tracking-wide text-primary">
                      ACTIVE
                    </span>
                  )}
                </DropdownMenuCheckboxItem>
              );
            })}
          </DropdownMenuContent>
        </DropdownMenu>
      </div>

      <div className="grid gap-1">
        <Label className={sidebarFormClasses.label}>GPS</Label>
        <div className="flex gap-2">
          <Input 
            className={cn("flex-1", sidebarFormClasses.input)}
            placeholder="14.5995, 120.9842"
            value={gps}
            onChange={(e) => {
              const v = e.target.value;
              setGps(v);
              const parsed = parseGps(v);
              if (!v.trim()) {
                setLat(null);
                setLng(null);
              } else if (parsed) {
                setLat(parsed.lat);
                setLng(parsed.lng);
              }
            }}
          />
          <Button 
            type="button" 
            variant="outline" 
            size="icon"
            className={sidebarFormClasses.button}
            onClick={getCurrentLocation}
            disabled={gpsLoading}
            title={gpsLoading ? "Getting location..." : "Use current location"}
          >
            {gpsLoading ? (
              <div className="h-4 w-4 animate-spin rounded-full border-2 border-current border-t-transparent" />
            ) : (
              <Crosshair className="h-4 w-4" />
            )}
          </Button>
        </div>
      </div>

      <div className="grid gap-1">
        <Label className={sidebarFormClasses.label}>Floor</Label>
        {showFloorInput ? (
          <div className="flex gap-2">
            <Input 
              className={cn("flex-1", sidebarFormClasses.input)}
              value={floor} 
              onChange={e=>setFloor(e.target.value)}
              placeholder="Enter floor name"
            />
            <Button 
              type="button" 
              variant="outline" 
              className={sidebarFormClasses.button}
              onClick={() => setShowFloorInput(false)}
            >
              Cancel
            </Button>
          </div>
        ) : (
          <Select value={floor} onValueChange={(value) => {
            if (value === "__custom__") {
              setShowFloorInput(true);
              setFloor("");
            } else {
              setFloor(value);
            }
          }}>
            <SelectTrigger className={sidebarFormClasses.selectTrigger}>
              <SelectValue placeholder="Select floor or add new" />
            </SelectTrigger>
            <SelectContent className={sidebarFormClasses.selectContent}>
              {defaultFloors.map((f) => (
                <SelectItem key={f} value={f}>{f}</SelectItem>
              ))}
              {floors.filter(f => !defaultFloors.includes(f)).map((f) => (
                <SelectItem key={f} value={f}>{f}</SelectItem>
              ))}
              <SelectItem value="__custom__">
                + Add new floor
              </SelectItem>
            </SelectContent>
          </Select>
        )}
      </div>

      <div className="grid gap-1">
        <Label className={sidebarFormClasses.label}>Note</Label>
        <Textarea className={sidebarFormClasses.textarea} value={note} onChange={e=>setNote(e.target.value)} />
      </div>
      <div className={`flex py-4 ${isEditing && (onDelete || onArchive) ? "justify-between" : "justify-end"}`}>
        {isEditing && (onDelete || onArchive) && (
          <div className="flex gap-2">
            {onDelete && (
              <Popover open={confirmOpen} onOpenChange={setConfirmOpen}>
                <PopoverTrigger asChild>
                  <Button type="button" variant="destructive" disabled={saving}>
                    Delete
                  </Button>
                </PopoverTrigger>
                <PopoverContent className={cn("w-64 text-center", sidebarFormClasses.popover)}>
                  <div className="space-y-2">
                    <div className="font-medium">Delete Establishment?</div>
                    <p className="text-sm text-muted-foreground">This action cannot be undone.</p>
                    <div className="flex items-center justify-center gap-2 pt-1">
                      <Button variant="outline" size="sm" className={sidebarFormClasses.button} onClick={() => setConfirmOpen(false)} disabled={deleting}>Cancel</Button>
                      <Button
                        variant="destructive"
                        size="sm"
                        onClick={async () => {
                          try {
                            setDeleting(true);
                            await onDelete();
                            setConfirmOpen(false);
                          } finally {
                            setDeleting(false);
                          }
                        }}
                        disabled={deleting}
                      >
                        {deleting ? "Deleting..." : "Delete"}
                      </Button>
                    </div>
                  </div>
                </PopoverContent>
              </Popover>
            )}
            {onArchive && (
              <Popover open={archiveConfirmOpen} onOpenChange={setArchiveConfirmOpen}>
                <PopoverTrigger asChild>
                  <Button type="button" variant="secondary" disabled={saving}>
                    Archive
                  </Button>
                </PopoverTrigger>
                <PopoverContent className={cn("w-64 text-center", sidebarFormClasses.popover)}>
                  <div className="space-y-2">
                    <div className="font-medium">Archive Establishment?</div>
                    <p className="text-sm text-muted-foreground">This will hide the establishment from the main list.</p>
                    <div className="flex items-center justify-center gap-2 pt-1">
                      <Button variant="outline" size="sm" className={sidebarFormClasses.button} onClick={() => setArchiveConfirmOpen(false)} disabled={archiving}>Cancel</Button>
                      <Button
                        variant="secondary"
                        size="sm"
                        onClick={async () => {
                          try {
                            setArchiving(true);
                            await onArchive();
                            setArchiveConfirmOpen(false);
                          } finally {
                            setArchiving(false);
                          }
                        }}
                        disabled={archiving}
                      >
                        {archiving ? "Archiving..." : "Archive"}
                      </Button>
                    </div>
                  </div>
                </PopoverContent>
              </Popover>
            )}
          </div>
        )}
        <Button type="submit" className={sidebarFormClasses.primaryButton} disabled={saving}>
          {saving ? (isEditing ? "Updating..." : "Saving...") : (isEditing ? "Update" : "Save")}
        </Button>
      </div>
    </form>
  );
}
