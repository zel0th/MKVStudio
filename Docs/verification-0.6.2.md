# MKVStudio 0.6.2 preview: verification scope

Base: `bacea8af68297b7c21786d540c329803f8dc8980` (corrected Infuse preview). Existing forced-sign handling and source/output safeguards are retained. The official build/release has not been replaced by this patch.

The provider's own [OpenAPI document](https://kinopoiskapiunofficial.tech/documentation/api/openapi.json) specifies `GET /api/v2.2/films/{id}/seasons`; its `SeasonResponse.items`, `Season.number`, `Season.episodes`, `Episode.seasonNumber`, `Episode.episodeNumber`, `Episode.nameEn` and `Episode.nameRu` define this implementation. Both names can be null. The existing transport uses ephemeral networking, 2 MiB response limit, user API key and no redirects for API requests. The search and import require user action and explicit series selection. No live API key, query or personal media was used for development.

New native tests registered in `Tests/SeasonPreparationTests.swift` and `Scripts/check-engine.py`:

- Mock seasons endpoint URL/header and exact season mapping; duplicate/missing titles (including a missing Russian title for S01E02 when S00E02 special is present, and rejection of a misfiled special within season 1); absent translations are not inferred from `nameOriginal`; only-empty vs replace; stale episode selection rejected; title punctuation remains in MKV while filename is SMB compatible; custom preset round-trip with temporary UserDefaults, strict validation.
- Known SHA-256 for `abc`, cancellation; existing three-episode integration now requires baseline digests to survive queue serialization, verifies output tracks and flags, reports an incomplete batch and an altered output, proves audit leaves altered output untouched. Original source checks and forced-sign regression remain intact.
- Mocked GitHub stable-release check: numeric `0.6.10 > 0.6.2`, installed preview newer than official release, invalid versions, no credential header, no download target followed.

Checks performed in the Linux staging environment: Swift syntax-tree parsing of changed `.swift` files, Python compile of the integration-runner script and `git diff --check`; these are **not native compilation or execution**. The Swift 6 / Xcode 27 native CI and manual UI validation are still required. Test runner now includes 43 integration scenarios; no claim that these native scenarios passed is made here. No user Mac, NAS, public media, real account or keys were accessed; no release or remote branch was modified.

## Limitations

The output checksum is a baseline generated after muxing: it proves unchanged bytes relative to the generated result, not fidelity of playback, media authenticity, or input integrity. Structure is checked through mkvmerge's identification, not decoding. A successful MKV open and correct internal tags/filename do not verify Infuse library grouping; that requires an actual separate scan and confirmation of series/season/episode identity within Infuse. Target names and codec IDs are checked against the plan, with language-code normalization; multiple archive/scenario versions are not merged. Verification is local only and never moves data. Queue history must be retained for later batch verification; old jobs lack a hash and are not marked verified. Validation of the full number of episodes in a show is separate from verifying the selected local set. A warning from mkvmerge is not treated as an unequivocally clean result.

The update checker does not verify binaries, download packages, change Gatekeeper settings, or claim notarization. Stable release availability is advisory; the user opens a fixed official releases page, if desired.
