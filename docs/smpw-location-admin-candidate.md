# SMPW location administration candidate (local, not deployed)

This additive server candidate builds on PR #30, merged as
`3509be55e237b3e06caa81ed260c8d2c96a2713f`. The role grant
`may_manage_locations` is separate from `may_publish` and `may_keyman`.
It defaults **false** for all existing and new grants. It does not bootstrap
any programme, congregation, manager, site, shift or booking. Production
activation and deciding who holds the role are separate user decisions.

## API contract

Capability discovery (`list_my_smpw_programmes`) adds the Boolean
`may_manage_locations` to each exact eligible programme. It is an optional
display hint for backward-compatible clients, not write authority.

- `read_smpw_location_admin(programme,scope)` requires explicit manager
  capability, a live verified session and exact current primary congregation.
  Returns programme/congregation/account plus at most 1000 location summaries,
  including disabled rows. Each summary has id, name, enabled, keyman_count,
  volunteer_count, revision. The read must never be projected into other
  publishers' cached data or used to prove current authority.
- `save_smpw_location(programme,scope,location,expected_revision,name,enabled,keyman_count,volunteer_count)`
  requires the same verified manager and serializes with slot publications and
  seat claims at the programme lock. Create a stable random location UUID with
  expected_revision=0; edits send the exact verified revision. Invalid
  capacity, missing/blank/overlong/control-character names and duplicates
  (programme, case-insensitive trimmed name) are rejected. The first exact
  unchanged create retry is idempotent; any changed/stale revision requires a
  fresh read and explicit review. Every configuration edit, including a trusted out-of-band operator edit, advances the revision. There is no hard delete endpoint. Disable
  fails if any current/future **published** interval exists, booked or not,
  because removing it would silently hide a shared arrangement. Published
  role capacities never change on location edit; future publications use the
  updated capacity. Response is the exact account, scope, programme and
  saved location record. No roster or identity metadata is returned.

The manager can change only the sites of the granted shared programme. A
manager grant does not imply schedule publishing or Keyman rights, and an Elder
or platform-admin rank alone does not confer the role. No RPC mutates grants
or allows clients to confer authority.

## Native integration next (not in this checkout)

1. Add optional capability to LiveSMPWProgramme with safe default false
   for existing caches. Keep publication and location management distinct in
   tab eligibility. Do not grant access based on congregation role labels.
2. Implement LiveSMPWLocationAdmin snapshot and revision-aware write adapter
   using the existing verified session/membership pre/post check, validated
   exact account/scope/programme/location and canonical requested fields.
   Accept 40001 as stale/review and 23505 as name taken; never retry a write
   with a changed or unknown payload. After ambiguous transport only refetch
   and compare the specific id + revision; do not assume success. A
   permission-denied read must blank the admin view. No offline writes.
3. Use the native SMPW Admin screen with separate Locations and Schedules
   actions. Only a fresh manager read can reveal/manage disabled locations;
   site detail uses name, active switch, 1–2 keymen, 1–4 volunteers, Save,
   explicit confirmation for changing status, refresh on conflict. Respect
   existing shared navigation, theme, drawers, scope and permission checks.
   Scope-check and clear any open editor immediately after a programme/scope
   change. Display published intervals may retain older capacity.
4. Real setup after approval: programme name, exact participating primary
   congregation IDs, explicitly authorized manager(s), publishers, eligible
   Keymen and a location/capacity list. Stage no enabled grants until the
   exact participant/location permission plan has been reviewed; no automatic
   copy of legacy account or role flags. Test a real authorized account from
   each participating congregation against one explicitly approved published
   interval, with two-row capacity and safe receipt behaviour.

## Legacy sources inspected locally

The standalone SMPW app (`~/Documents/smpw`) obtains actual site names from
the old Supabase `locations` table; there is no seed/site name list in source.
Its `LocationsManagement.tsx.bak` and `TimeSlotsManagement.tsx.bak` are
older admin implementation remnants, not authoritative production settings.
It had single, weekly-until, weekly-forever rules, per-occurrence exceptions,
and direct client schedule insert/update/delete. Its UsersManagement
component labels admin, superadmin and Keyman through old profile flags.
These are not safe automatic mappings to Fellow Workers programme authority.

No old live database, credentials, participant roster or personal data were
read. Real locations can be supplied via a specifically authorized,
minimal read-only location/settings export or confirmed by the owner, not by
using the old sample site names. Bid ranking/award, cancellation/withdrawal,
emergency notifications, perpetual recurrence, and who may delegate roles
remain deliberately undecided. Direct booking currently works with bounded
published dates, separate from any future bidding policy. Participant
occupancy readbacks intentionally do not reveal names.

## Local verification

`scripts/run-smpw-location-admin-db-test.sh` runs in a new Unix-socket
disposable Postgres cluster, never Supabase production, after the original
booking fixture. It checks no seeded authority, denial to publishers,
superadmins without grants, guests even with a synthetic manager grant, and anon, direct-table denial, exact
programme/congregation, independent manager capability, invalid capacity and
name, duplicate names, create receipt and changed retry, disabled-site
listing, immutable published capacities, stale updates, blocked disable with
future published slots, revocation and concurrent exact-version updates
(one winner). The original cross-congregation booking concurrency test
remains separate in CI. No deployment, native integration, real account
verification or live write is claimed.
