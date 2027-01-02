# SMPW shared booking candidate (not deployed)

Locations default to one keyman and two volunteers and support one or two keymen and one to four volunteers. Publication snapshots that capacity into each interval; subsequent location changes do not reinterpret published seat identities.
Competitive bid-award policy is outside this candidate.

This additive migration is a **server contract candidate**, not an activation,
not an iPhone release, and not a real permission change. It seeds nothing.
All programme, congregation, individual and site grant rows are trusted
operator-only and default disabled. Access requires exact verified current
primary membership, non-guest status, active programme + congregation +
individual grant and the existing live session check. No self-grant endpoint,
role inference, cross-congregation roster read, service key in a client,
or arbitrary profile/individual identity parameter.

## RPCs
- `list_my_smpw_programmes()`: eligibility and capability hint for visible
  tab/Home card, empty without grants. Cached result is never write authority.
- `read_smpw_snapshot(programme,scope,first_day,last_day)`: ≤42 civil days;
  enabled sites (max 1,000) with configured capacity, published intervals (max 30,000) with immutable published capacity, occupied seat numbers, own confirmed
  booking IDs plus site-local zone and authoritative absolute instants.
  Other publishers' names are intentionally not exposed in this first
  contract. Access must be verified freshly on network reads.
- `publish_smpw_slots(programme,scope,slots)`: explicit publisher capability;
  atomic bounded batch of up to 500 slots [{location_id,local_day,start_hour}],
  exact site, even hour 6–18, starts in future and no more than 366 days.
  Duplicate published slot ID is idempotent; same location/date/interval
  shares capacity across every congregation. Native recurrence can expand
  bounded dates; indefinite availability generation is not yet implemented.
- `claim_smpw_seat(programme,scope,slot,seat,request_id)`: seat 1 through the published keyman count requires explicit Keyman capability; remaining seats up to the published total are Volunteer. Programme-wide serialization,
  unique seat, no simultaneous overlapping confirmed shift within the same
  programme, touching shift allowed. Exact account/scope/request/slot/seat
  receipt, stable confirmed/full/conflict/closed results. Retry only same
  request identity; authorization rechecked even for receipt retry. A changed
  payload under same request ID is rejected. Receipt must reach client or be
  read back before a Home/My Schedule card becomes confirmed.

No cancellation policy, emergency notification, perpetual recurrence engine,
bid creation/award, delegation administration, location administration,
multi-programme overlap rule, secondary/hosted membership permission, or
live transport is included. Before production: review role and bid policy,
capacity/read pagination and rate limits, cancellation/receipt retention,
credential/session and grant revocation under concurrent operations,
write/read privacy and access audit, actual server/native scoped integration
and encrypted cache. Do not deploy this file or turn on grants before review.
No signed native app change. Synthetic calendar preview intentionally does
not write the user's real calendar. Once real booking is confirmed, an
EventKit review sheet can use authoritative site-zone start/end (not
device-local hour). 06:00 Asia/Manila on Feb 8 is 07:00 Asia/Tokyo.

## Verification (disposable PostgreSQL only)
Run `scripts/run-smpw-shared-booking-db-test.sh`; new isolated Unix socket
cluster with exact existing schema fixture prelude and pinned migration.
It checks default closed, explicit publisher/keyman, guest, no programme
grant including superadmin, foreign scope, anon, direct table denial,
atomic batch rollback and idempotency, time zone conversion, two
congregations competing for the last volunteer seat (one confirmed, one full),
both default and larger-location seat races, larger-location role guards, immutable published capacity, matching exact retry receipt, mismatched request rejection, only winner
confirmed in own snapshot, same-time other-site conflict, touching time,
and congregation revocation denying both fresh read and old-receipt replay.
This proves the candidate only, not production or multi-device sync.
