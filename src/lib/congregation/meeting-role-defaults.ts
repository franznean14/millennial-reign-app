/**
 * Advisory program-role suggestions for a reviewed weekly meeting occurrence.
 *
 * This is pure planner logic, not authorization, persistence, eligibility
 * inference or auto-assignment. Pass only server-projected current approved
 * candidates and separately reviewed visitor references, not profile traits.
 * Future combined planner must recheck these at its own RPC/CAS boundary.
 */
export type MeetingKind = "midweek" | "weekend";
export type ProgramRole =
  | "chairman"
  | "public_talk_speaker"
  | "watchtower_conductor"
  | "watchtower_reader"
  | "opening_prayer"
  | "closing_prayer";

export type CandidateRef =
  | Readonly<{ kind: "primary_member"; id: string }>
  | Readonly<{ kind: "verified_visitor"; id: string }>;

export type DefaultSource =
  | Readonly<{ kind: "role"; role: "chairman" | "public_talk_speaker" }>
  | Readonly<{ kind: "regular_watchtower_conductor" }>;

export type AcceptedDefault = Readonly<{
  source: DefaultSource;
  sourceRevision: number;
}>;

export type RoleSelection =
  | Readonly<{ kind: "selected"; candidate: CandidateRef; origin: "manual_override" }>
  | Readonly<{ kind: "selected"; candidate: CandidateRef; origin: "accepted_suggestion"; accepted: AcceptedDefault }>
  | Readonly<{ kind: "pending_visitor"; localReference: string }>;

export type ReviewedRole = Readonly<{
  revision: number;
  selection: RoleSelection | null;
}>;

export type RoleSuggestion = Readonly<{
  candidate: CandidateRef;
  source: DefaultSource;
  sourceRevision: number;
}>;

export type RolePlanStatus =
  | "choose_manually"
  | "suggestion_available"
  | "source_not_approved"
  | "visitor_review_required"
  | "selection_not_approved"
  | "default_changed_review_required"
  | "override_preserved"
  | "reviewed_selection";

export type RolePlanRow = Readonly<{
  role: ProgramRole;
  selection: RoleSelection | null;
  suggestion: RoleSuggestion | null;
  status: RolePlanStatus;
  reviewRequired: boolean;
}>;

export type RolePlanInput = Readonly<{
  kind: MeetingKind;
  roles: Readonly<Partial<Record<ProgramRole, ReviewedRole>>>;
  regularWatchtowerConductor: Readonly<{ revision: number; candidate: CandidateRef }> | null;
  /** Actual approvals are role- and occurrence-specific; no names/gender inference. */
  isApproved: (role: ProgramRole, candidate: CandidateRef) => boolean;
}>;

const ROLE_ORDER: Readonly<Record<MeetingKind, readonly ProgramRole[]>> = {
  midweek: ["chairman", "opening_prayer", "closing_prayer"],
  weekend: [
    "chairman",
    "public_talk_speaker",
    "watchtower_conductor",
    "watchtower_reader",
    "opening_prayer",
    "closing_prayer",
  ],
};

function sameCandidate(a: CandidateRef, b: CandidateRef): boolean {
  return a.kind === b.kind && a.id === b.id;
}

function sameSource(a: DefaultSource, b: DefaultSource): boolean {
  if (a.kind === "role") return b.kind === "role" && a.role === b.role;
  return b.kind === "regular_watchtower_conductor";
}

function candidateApproved(plan: RolePlanInput, role: ProgramRole, candidate: CandidateRef): boolean {
  // A non-member speaker reference can be proposed only through separately
  // verified visitor approval. Even then, prayer needs its own role approval.
  if (candidate.kind === "verified_visitor" && role !== "public_talk_speaker" && role !== "closing_prayer") {
    return false;
  }
  return candidate.id.length > 0 && plan.isApproved(role, candidate) === true;
}

function sourceFor(kind: MeetingKind, role: ProgramRole): DefaultSource | null {
  if (role === "opening_prayer") return { kind: "role", role: "chairman" };
  if (kind === "weekend" && role === "closing_prayer") return { kind: "role", role: "public_talk_speaker" };
  if (kind === "weekend" && role === "watchtower_conductor") return { kind: "regular_watchtower_conductor" };
  // Midweek closing prayer and other program slots require separate selection.
  return null;
}

type Proposed =
  | Readonly<{ suggestion: RoleSuggestion; unavailable: false }>
  | Readonly<{ suggestion: null; unavailable: boolean }>;

function proposedDefault(plan: RolePlanInput, role: ProgramRole): Proposed {
  const source = sourceFor(plan.kind, role);
  if (!source) return { suggestion: null, unavailable: false };

  if (source.kind === "regular_watchtower_conductor") {
    const regular = plan.regularWatchtowerConductor;
    if (!regular) return { suggestion: null, unavailable: false };
    if (!candidateApproved(plan, role, regular.candidate)) return { suggestion: null, unavailable: true };
    return { suggestion: { candidate: regular.candidate, source, sourceRevision: regular.revision }, unavailable: false };
  }

  const current = plan.roles[source.role];
  if (!current?.selection) return { suggestion: null, unavailable: false };
  if (current.selection.kind !== "selected") return { suggestion: null, unavailable: true };
  const candidate = current.selection.candidate;
  if (!candidateApproved(plan, source.role, candidate) || !candidateApproved(plan, role, candidate)) {
    return { suggestion: null, unavailable: true };
  }
  return { suggestion: { candidate, source, sourceRevision: current.revision }, unavailable: false };
}

/** Return fixed role slots and suggestions; never mutates roles/selections. */
export function planProgramRoles(plan: RolePlanInput): readonly RolePlanRow[] {
  return ROLE_ORDER[plan.kind].map((role) => {
    const selection = plan.roles[role]?.selection ?? null;
    const { suggestion, unavailable } = proposedDefault(plan, role);
    if (!selection) {
      return { role, selection, suggestion, status: suggestion ? "suggestion_available" : unavailable ? "source_not_approved" : "choose_manually", reviewRequired: true };
    }
    if (selection.kind === "pending_visitor") {
      return { role, selection, suggestion: null, status: role === "public_talk_speaker" ? "visitor_review_required" : "selection_not_approved", reviewRequired: true };
    }
    if (!candidateApproved(plan, role, selection.candidate)) {
      return { role, selection, suggestion, status: "selection_not_approved", reviewRequired: true };
    }
    if (selection.origin === "manual_override") {
      // An intentional override remains chosen even if the chair/speaker or
      // configured regular conductor changes; show the alternative separately.
      return { role, selection, suggestion, status: sourceFor(plan.kind, role) ? "override_preserved" : "reviewed_selection", reviewRequired: false };
    }
    const current = suggestion && sameCandidate(selection.candidate, suggestion.candidate)
      && sameSource(selection.accepted.source, suggestion.source)
      && selection.accepted.sourceRevision === suggestion.sourceRevision;
    return {
      role, selection, suggestion,
      status: current ? "reviewed_selection" : "default_changed_review_required",
      reviewRequired: !current,
    };
  });
}

/**
 * Prepare a selection after a human explicitly accepts the exact suggestion.
 * Recompute against current source revision; stale suggestions return null.
 * This is NOT a write or a substitute for meeting CAS, authority/publish checks.
 */
export function acceptProgramRoleSuggestion(
  plan: RolePlanInput,
  role: ProgramRole,
  shown: RoleSuggestion,
): RoleSelection | null {
  if (!ROLE_ORDER[plan.kind].includes(role)) return null;
  const candidate = proposedDefault(plan, role).suggestion;
  if (!candidate || !sameSource(candidate.source, shown.source)
      || !sameCandidate(candidate.candidate, shown.candidate)
      || candidate.sourceRevision !== shown.sourceRevision) return null;
  return {
    kind: "selected",
    candidate: candidate.candidate,
    origin: "accepted_suggestion",
    accepted: { source: candidate.source, sourceRevision: candidate.sourceRevision },
  };
}
