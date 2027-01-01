-- Visit history feed: fetchEstablishmentVisits/fetchContactVisits in src/lib/db/visit-history.ts
-- (getRecentBwiVisits, getBwiVisitsPage) order by visit_date desc, created_at desc and
-- paginate with .range(). The existing calls_establishment_id_idx / calls_householder_id_idx
-- (single-column) don't cover that sort, so Postgres re-sorts the whole matching set on every
-- page. Composite partial indexes matching each branch's filter + sort let it walk the index
-- directly for the LIMIT/OFFSET page.

CREATE INDEX IF NOT EXISTS calls_establishment_feed_idx
  ON public.calls (visit_date DESC, created_at DESC)
  WHERE householder_id IS NULL AND establishment_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS calls_contact_feed_idx
  ON public.calls (visit_date DESC, created_at DESC)
  WHERE householder_id IS NOT NULL;
