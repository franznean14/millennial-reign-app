# Profile INSERT scope guard

Live read-only metadata inspected by project owner thread confirmed the
authenticated and anonymous profile table INSERT grants, historical
Profiles: Insert own RLS predicate (id = auth.uid()), incumbent admin policy,
and existing BEFORE UPDATE scope trigger; no INSERT scope guard. A normally
created Auth user already receives a default profile from handle_new_user,
but a confirmed user whose profile is missing could insert a new profile
claiming an arbitrary existing congregation, Elder and role=admin. A disposable
fixture reproduces this under the observed grant/policy. No real profile was
queried, created, changed, or tested.

## Minimal compatibility patch

A private BEFORE INSERT trigger checks own identity for a non-admin
authenticated caller. Its missing-profile recovery can create only a
non-guest, unassigned ordinary account with at most the existing pioneer-only
privileges. It rejects fabricated congregation, group, Elder, Ministerial
Servant or admin/superadmin fields. This is additive defense to existing RLS;
no legacy UPDATE policy, profile assignment/transfer, congregation creation,
or data policy changes. It does not retroactively prove or rewrite historical
membership or revoke incumbent trusted admin_users authority.

A straightforward REVOKE INSERT or stricter own-insert policy would risk
breaking the web client's existing profile UPSERT, which passes through
INSERT checks before conflict UPDATE. The trigger instead holds a key-share
lock on the already-existing own profile before allowing the INSERT candidate
to proceed to conflict handling. A concurrent trusted deletion cannot leave a
gap in which that candidate recreates the row with unauthorized privilege.
The exact current BEFORE UPDATE trigger from
20260402140000_profiles_allow_elder_admin_guest_toggle.sql remains the
authority gate on conflict UPDATE. A true missing profile cannot use this
existing-row exception.

Existing authorized platform admins are checked against public.is_admin
(the admin_users table), not client metadata or a candidate role string.
Trusted database/Auth trigger calls with no authenticated request UID continue
the current safe default profile creation. Null UID in anon/authenticated
Data API role cannot bypass the guard. Normal handle_new_user is tested with
its exact source from the restore migration, including malicious metadata
ignored by its column list. No new arbitrary-user management pathway added.
The new private trigger function has no client EXECUTE grant.

## Proof

The isolated PostgreSQL runner scripts/run-profile-insert-scope-guard-db-test.sh
uses a private fresh temporary socket/cluster. Reproduces the inherited
orphan authorization flaw conditionally on the verified metadata, then
asserts:
- anon/null-UID, cross-ID, orphan direct insert and orphan UPSERT claiming
  primary, role or congregation privileges are denied;
- unassigned safe recovery works, subsequent unauthorized self-assignment is
  rejected;
- existing publisher profile UPSERT works, fabricated primary/Elder does not;
  legitimate existing Elder UPSERT continues;
- incumbent trusted admin_users superadmin insert remains possible through
  existing policy;
- actual base handle_new_user trigger creates defaults even if metadata
  contains fabricated authority;
- two concurrent connections (trusted delete and unsafe existing-row UPSERT)
  cannot create an unauthorized replacement after deletion.
The existing verified first/additional congregation setup fixture also applies
the guard and passes its concurrency checks unchanged.

## Rollout

Independent exact-head CI, deployed policy/trigger audit and staged synthetic
client smoke must precede any release, with no production fixture writes.
Apply this guard before exposing territory records to clients. If the
territory migration has an earlier timestamp than this guard after the guard
is applied, recreate the still-unapplied territory migration with CLI
timestamp after this one rather than force unknown migration history. No
territory scope should be enabled until the guard is read back and the
remaining territory release gates pass. Any historical-profile review must
use separately authorized evidence, not infer an actual incident from this
conditional reproduction.
