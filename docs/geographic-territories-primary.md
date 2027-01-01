# Geographic territories — primary workspace release candidate

Existing main does not have geographic polygon storage. There is no legacy
householder/BWI/contact/visit migration, backfill, inferred historical ownership,
or contact write introduced by this branch. Existing profile scopes are unchanged.
Overlapping territories are deliberately permitted; if a GPS pin matches
more than one the native client must require an explicit choice.

## API

Only authenticated, confirmed, non-anonymous, non-guest accounts with an
exact currently assigned primary profile congregation may list. Existing
enrolled-factor AAL requirement applies (cong_private.setup_actor_verified).
An additional setup membership grants no ordinary access. Write privileges
require the profile's exact Elder or Ministerial Servant; global admin alone
has no override. All backing tables and helpers are private and not directly
granted to clients.

POST /rest/v1/rpc/list_my_territories
{"expected_congregation":"<verified primary UUID>"} returns JSON object
with account_id (actor UUID), congregation_id (primary UUID), can_manage
(boolean), territories (array), assignment_options (array).
Each territory is an object with id (UUID), congregation_id (UUID), name,
geographic_boundary (array of {latitude: number, longitude: number}),
revision (positive integer), assignment (nullable display label),
assignment_member_id (nullable UUID), assignment_group_name (nullable string).
Each option has member_id (nullable UUID), group_name (nullable string),
label (string). Non-managers return an empty options array. Assignment
options represent verified current same-primary members or extant group_name
labels, not grants of authority. There is no separate authoritative legacy
field-service-group table. Labels are normalized, bounded by Unicode codepoint
count (250 for names, 120 for groups), and control/format-free. Malformed
labels are omitted/resolved to unassigned instead of invalidating an unrelated
manager's whole list.
If an assignee departs, the current response masks that stale name/id;
the revision and private history stay unchanged.

POST /rest/v1/rpc/save_my_territory body keys:
expected_congregation (verified primary UUID), territory_id (UUID),
expected_revision (0 for new; exact reviewed value for existing),
territory_name (trimmed 1–80 chars), geographic_boundary (array of vertices),
assignment_member_id (UUID or null), assignment_group_name (string or null).
Both assignment keys required; mutually exclusive. Returns one territory
object (shape above), not a list. Every successful update increments once and
atomically adds an immutable private revision. Conflict or ambiguous send
means reload and review; do not replace expected revision or blindly retry.
No offline writes/deletion endpoint. UUID is congregation-scoped, not global.
Repeated name in the same congregation or stale write returns revision conflict.

Geometry matches native local-planar contract: finite numeric longitude /
latitude, 3–250 vertices, no repeated closing vertex, foldback, self-crossing,
self-touch or zero area, poles/dateline-spanning rejected. Separate territory
boundaries may overlap. Primary scope is checked before locks and rechecked
under lock; assignment eligibility is locked through commit. 500 territories
max per unit, 1000 manager assignment options max; no silent truncation.

## Proof and release gates

Run PG_BIN=/opt/homebrew/opt/postgresql@16/bin scripts/run-congregation-territory-db-test.sh
against the disposable local fixture, using exact setup/additional migrations
and the legacy profile trigger. Existing setup fixture remains independently
tested. No production DB reads/writes, migration or live installation was
performed in this branch. Full migration-chain staging/advisors, exact
deployed policy review, required CI, approved migration, signed-in synthetic
native read/write/role/transfer/ambiguous-outcome tests and exact release review
are required before production use. No client secondary-workspace scope or
legacy history assumptions are introduced.
