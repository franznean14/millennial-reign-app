# Personal ministry offline write pilot

Disabled by default. Only an explicit, currently verified account + primary
congregation grant in `cong_ministry_private.enabled_owners` may write. Do not
enable for all or grant BWI/partner access via this contract. Deployment and
owner activation are distinct gates.

`POST /rest/v1/rpc/apply_personal_ministry_intent` requires exact
`p_workspace`, `p_kind` ("contact", "visit", "todo"), `p_record_id`,
`p_request_id`, `p_base` and `p_next`. Null base creates; null desired
value deletes. All existing rows compare the original editable value, under
row lock, before changing only those fields. Receipt scope and SHA-256 of
the canonical request are checked under a transaction lock. No receipt is
written on rejected/failed CAS; identical successful retry returns the
same ID without a duplicate mutation. Every invocation rechecks auth
session, MFA, verified non-guest primary membership, pilot grant and
ownership; transfer/deconfirmation removes the grant. Existing web RLS
grants are unchanged.

- Contact: exact keys name, statuses, note (nil normalizes to empty), lat,
  lng (null for new contacts; existing pins unchanged). Soft-delete only
  with no dependent call/to-do.
- Call: exact keys contact_id, visit_date, note. New call requires active
  owned personal contact; existing contact/date locked to avoid changing
  field-service visit identity. Delete requires no linked to-do or daily
  study reference, with daily table lock ordered before the call lock.
- To-do: exact keys contact_id, call_id, body, is_done, deadline_date.
  Parent, if any, must be owned and personal. Linked call/contact pair
  must match; existing targets cannot be reassigned.
- Shared, BWI, guest-named, partner, archived or foreign rows rejected.
  No implicit grant, hours/study mutation, cascading delete or caller
  supplied actor metadata.

Native clients persist encrypted device-only drafts bound to the owner and
congregation. Online Save may dispatch in the current verified presentation.
Cold/offline drafts require explicit Review & Sync; this prevents old
membership epochs from silently resending a draft after regrant. The
server CAS is authoritative. Transport uncertainty retains the same
immutable request; never allocate a new ID. Rejected/conflict drafts are
not overlaid on the latest server data. No server writes or publisher
enrollment occur merely by viewing/editing offline.

Validation: local database fixture uses the current field session verifier
from the preceding migration, covers create/update/delete, retry, foreign
and BWI/parent denial, default-disabled, transfer and deconfirmation
revocation, MFA assurance, dependent-row rejection, and simultaneous
same-baseline writes (one wins). Production schema/metadata preflight,
exact CI and owner-authorized release remain required.
