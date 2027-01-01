# Owner-only meeting planner test capability

The schema migration is **off by default**. It does not add or change actual congregation overseer/helper appointments, password/MFA policy, membership, other data access, or the existing planner rollout.

After a trusted operator enables a single private row for the verified creation owner in the approved primary congregation, the owner can exercise program setup, workbook processing, nonstudent assignments, eligibility decisions, pair review, combined review/publish and history. Every request remains authenticated, recent AAL2, live MFA factor/session, non-guest and current scoped Elder; the protected creation_owner and admin_users bindings are checked. Ordinary Elders and everyone else keep their prior exact roles. A pilot is never accepted as a real overseer grantor.

Pilot reviews carry a negative grant revision, distinguishable from positive actual appointment revisions. Revocation/renewal increments the revision; expired/revoked pilot review cannot authorize a new publication. Current/published assignments and actor history remain unchanged by disabling. All actual program/duty business rules and conflict checks still apply. Publication is real, not simulated: use drafts for exploration unless the intention is to publish an actual congregation schedule.

Only a trusted operator can enable the private row. Scope and owner immutable; revocation via enabled=false. Do not delete rows to reset revisions. No broad global role override and no client-visible table privileges.

Deployment: apply migration default-off after exact schema preflight, separately confirm enabling one verified owner + Mandurriao pilot through Jan 9 UTC, then verify exact row and all table/function grants. Do not add appointments or publish records during activation.
