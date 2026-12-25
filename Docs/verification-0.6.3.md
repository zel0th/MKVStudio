# MKVStudio 0.6.3 preview: Kinopoisk search

Exact base commit `242b386f707f15fbac9679abcb40de8ce81518ab`, tree `c8fca60cc1300d9a10f39c2fe1afa1ba5a70c4fd` (native-green 0.6.2). The prior validated muxing, forced-subtitle and season title mappings remain unchanged. The exact new preview trigger is `codex/kinopoisk-search-0.6.3`; existing release/preview workflows are retained.

## Diagnosis

The user's indefinite loading symptom was reported in the app; their key, Keychain, actual connection and provider quota are not available for this reproduction. In the baseline, both searches synchronously called Security on MainActor, and the HTTP continuation relied entirely on URLSession delegate completion. Keychain access may require authorization after app replacement, potentially causing a prompt behind a sheet. A missing transfer completion could keep the UI busy; unsolicited NSURLErrorCancelled was silently treated as caller cancellation. Query edits could also leave an old in-flight request associated with the displayed text.

The [provider's OpenAPI document](https://kinopoiskapiunofficial.tech/documentation/api/openapi.json) confirms `GET /api/v2.2/films` with keyword/year/page, `GET /api/v2.2/films/{id}` and `/seasons`, X-API-KEY, the current upper ID bound 17,000,000, and statuses 400/401/402/403/404/429/500. No speculative alternate provider or undocumented fallback was added. Literal + is percent-encoded to avoid form-style decoding as a space.

## Repair

- The same Keychain item is read only when requested, on a dedicated background serial queue, without interaction during search (Apple [kSecUseAuthenticationUIFail](https://developer.apple.com/documentation/security/ksecuseauthenticationuifail)). An independent eight-second deadline/cancel resumes the waiting Swift task once, even if the synchronous read is delayed. A late Security result is ignored. No keychain deletion, migration or access policy change. Explicit interactive access check, save and delete in Settings are still available and off the main actor; the automatic read requests noninteractive behavior while the explicit actions permit the normal system authorization flow.
- BoundedHTTP uses ephemeral no-cache/no-cookie transport, independent 30-second wall-clock deadline, cancellation and unchanged byte limits; completion is guarded once, including delayed setup. It still refuses API redirects and strips the credential for supported poster redirects. HTTP errors, timeout, DNS, TLS and malformed responses are actionable and do not include response bodies or key values. No credential appears in URL.
- Each new search reads the current saved key; details use the selected result's client. Film search and season search show progress stages, allow stop or changed input and ignore stale callbacks. Query changes clear previous results/preview and pagination. A successful empty page is distinguished from failure. The season lookup still matches exact selected ID/season and explicit language fields.
- Existing metadata import remains atomic and source files untouched. Per-request deadline is not an overall multi-request operation budget; details can require film, staff, local metadata and poster stages. Explicit Stop is available during lookup, with the original close/cancel affordance. A denied/expired key, inaccessible API or exhausted quota cannot be made to succeed locally; the app now explains the problem.

## Testing

Native integration cases now include 46 scenarios, with new blocked credential deadline/cancellation, search result/failure/empty/retry state, stale input and stop, and existing local HTTP fixture extended to test a hard deadline, unsolicited cancellation and safe DNS/TLS/timeout error messages. No actual Keychain, personal media, live API key or protected material is used by the new fixture tests. The real poster/muxing fixture, prior season regressions and read-only update checks remain registered.

Local Linux validation is limited to syntax-tree parsing, fixture schema and source/workflow checks; native Swift 6 compilation and 46 integration scenarios must run in the separate macOS CI preview. Actual Keychain/system authorization dialogs, live API requests and UI behavior on the user's Mac are not verified.
