# Phase 4 search implementation design

## Authorization

The user requested ten agents **to modify and finish**, rather than another design interview. Proceed on the existing Flutter/SQLite/http stack. The selected engineering approach is a repair of existing search sessions and callers, not a second search system. No push, production SQL, deployment, dependencies, financial regrouping or Phase3 acceptance is authorized. Phase3's final full-suite baseline is 4776 passed /73 skipped /13 failed.

## User-visible contract

- One patient result list: exact, prefix, contains, similar; identity-bearing local and remote hits, twenty visible initially and twenty more per explicit continuation. Server representation replaces the same canonical local identity in the same presentation scope. Different IDs never merge by name, phone or file code.
- Local-only/offline lookup has its own thin keyset continuation; legacy15/40 suggestion caps are not a completeness claim. Preserve unresolvable legacy cards separately and never synthesize a PID. No history import/read to construct a thin canonical hit.
- File code belongs to the exact selected identity. Missing/ambiguous attribution is unavailable, not borrowed from a namesake. Raw names, phone values, money and stored IDs are unchanged.
- Rich debt/archive/activity filters remain locally verified and explicitly labelled local-only; do not show unverified remote hits under them. Preserve existing rich-card financial behavior. Do not certify legacy aggregate filtering as a globally complete remote search. Ordinary identity search uses the thin unified list; empty-query browsing remains unchanged.
- Errors are not empty success. Retry failed continuation at the attempted raw cursor, keeping previous results. Cursor follows consumed raw rows, never visible rows. Detect nonprogress/repeated pages and bound automatic draining to four raw pages per user action, retaining a reachable continuation if the visible page is sparse.
- Cancellation owns one HTTP request only. Cancel debounce, send scoped abort where supported, prevent obsolete auth retries, and retain generation guards for unsupported/racing abort. No promise that HTTP abort terminates SQL.
- Scope loss clears stale rows and cursor even with unchanged text. Compare DB/repository/context/account identity, membership/staff permits and lease validity. Presentation clinic is not authorization. Preserve allowed local/no-owner and shared-patient semantics.
- A pending open intent expires when query/scope changes or widget unmounts; retain exact registry/name/context checks and desktop embedded selection. No disposed ref access after await.

## Shared interfaces (names fixed for independent workers)

`lib/data/sync/transport.dart` (Agent01):

- `PatientSearchCancellation`: `bool get isCancelled`, `Future<void> get whenCancelled`, synchronous idempotent `void cancel()`.
- Optional `CancellablePatientSearchTransport`: `Future<PatientSearchResult> searchPatientsV2Cancellable({required String query, PatientSearchCursor? after, int limit = 21, required PatientSearchCancellation cancellation})`. Existing UnifiedPatientSearchTransport remains compatible.

`lib/data/search/patient_search_session.dart` (Agent01):

- Add `typedef LocalPatientSearchPage = PatientSearchResult Function(String query, PatientSearchCursor? after, int limit)`.
- Constructor accepts optional `localPageSearch`, `Object? Function()? scopeKey`, `bool Function()? scopeValid`; preserve existing parameters/tests.
- Public `void refreshScope()` invalidates/restarts same-text search only when scope changes; dispatch/publication/retained-hit access also revalidate. `retry()` retries failed continuation, otherwise first page. `hits` is combined ranked visible budget. Existing `token`, status, loading, failure, serverHits remain usable. Enforce `1 <= pageSize <= 49`.

`lib/data/repositories/patient_search_repository.dart` (Agent03):

- `LocalPatientSearchRepository(Repositories repos)` and `PatientSearchResult searchPage(String query, {PatientSearchCursor? after, int limit = 21, String? clinic, Set<String>? allowedClinics})` using only thin projections. Null permits means existing unrestricted policy, empty means deny. Implement exact-ID-inclusive order and guarded Unicode phone/secondary JSON matching; no full-history materialization or raw-data writes.

`lib/features/patients/patient_search_factory.dart` (Agent04):

- Move/rebuild `createAppPatientSearchSession(WidgetRef ref, {String? Function()? clinicFilter, bool Function()? localOnly, Object? Function()? filterKey})` using local page repository, live scope snapshot and safe provider subscriptions/lifecycle.
- `lib/features/patients/unified_search_section.dart` re-exports factory for existing imports. Factory owner does not edit shared section.
- New `patient_search_scope.dart` owns bounded permit/snapshot reading and pure tests; coordinate existing membership semantics, no changes to Phase3 repository files.

`UnifiedSearchServerSection` (Agent05):

- Preserve old named arguments, default empty `localKeys`/false `hasLocalResults`; add `bool showAllHits = false`, `String? localOnlyLabel`.
- New production identity-search callers pass `showAllHits: true` and do not render a competing legacy local tier. Render `session.hits` in that mode, local/server origin and file number, exact hit keys and exact opener. Legacy name keys are never identity evidence; if caller retains local tier, only proven ID/clinic keys may suppress.
- Phone/desktop may use old rich-card rendering under explicit local-only filter label without a remote tail. They must invalidate pending search/open intent when those controls change.

Debt interfaces (Agent09 owns `debts_cloud_transport.dart`):

- Add optional `CancellableDebtsCloudSearchTransport.searchDebtsCancellable(DebtsCloudQuery query, PatientSearchCancellation cancellation)` returning `Future<List<DebtCloudRow>>`; reuse Agent01 cancellation type.
- Preserve existing debt transport API. Agent08 adds session `invalidate()`, `dispose()`, `retry()` and optional dynamic transport/scope getters without breaking its positional constructor.

## Resource/consistency policy

Fixed authorized datasets are the completeness oracle. No cross-page snapshot guarantee under arbitrary concurrent edits. Bound each SQL returned page to49+1 maximum and each auto-drain to four pages; do not silently truncate remaining IDs. Retained visible rows grow only on explicit More and clear at generation end; avoid an additional unbounded hidden cache. Source heads/lookahead are at most one bounded page per stream beyond visible rows. If implementation cannot uphold this, report the precise blocker instead of claiming acceptance.

## Alternatives

Rebuilding the stack or importing histories was rejected for identity/cost risk. Expanding remote rich filters requires unavailable facts and broader SQL changes; use honest local-only mode now. A narrowly scoped new debt projection migration may remove the proven name-based file-code fallback, but is never applied here. Preserve five-argument patient RPC and opaque cursor keys.

## Evidence and acceptance

Ten discovery reports under `docs/superpowers/research/2026-12-06-phase4-agent*.md` supply source evidence, not passing tests. Require RED/GREEN tests for owning changes; actual phone/clinic/desktop/offline wiring, same-name distinct IDs,20/21/40/41/45 boundaries, malformed replies, retry-current-page, nonprogress, cancellation isolation, scope loss and stale/unmounted opens. Preserve existing tests/assertions/performance gates and full Phase3 failures. Parent runs final serial integration, analyzer and full suite; no certification from worker counts or fake SQL parity.
