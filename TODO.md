# Deferred Speech Runtime integration

This checklist records work deferred while the current Speech Runtime and catalog integration is
published. The operational contract and current transcription selections are in
[Transcription & speakers](Docs/development/transcription.md).

## Speech operations still to integrate

- [ ] Move remaining supported speech work to Speech Runtime: VAD, Smart Turn, noise and echo
  enhancement, source and Nemotron diarization, CTC word alignment, and text post-processing with
  replacement rules.
- [ ] Verify each operation against current LokalBot behavior and quality fixtures before removing
  a local implementation, dependency, or model download. Preserve existing transcript timing,
  language behavior, speaker attribution, and technical-term handling.
- [ ] Keep Pyannote and its unique voice embedding/profile behavior until a replacement passes
  parity checks. Do not remove it based only on API availability.
- [ ] Keep recording independent of Speech Runtime availability and restart. Persist audio and
  processing intent through runtime failures; surface the failure and allow retry. Do not silently
  load a fallback speech model or switch providers.
- [ ] Confirm SpeechCast and Screenpipe remain independent clients: explicit model/operation
  selection, shared model use, no cross-client unload, and no recording or transcript loss.

## Memory budget and background work

- [ ] Add a hard admission policy before starting a model load or other heavy inference. Include
  LokalBot resident/helper processes and Speech Runtime's `/health` daemon and worker memory.
- [ ] Deduplicate process accounting by PID. Use physical footprint once per process; do not add
  RSS to footprint or count a helper again when it also appears in the operating-system sample.
  Treat missing or stale PID/health data as unknown, not as free headroom.
- [ ] Use current macOS memory-pressure signals alongside measured process footprint. Do not infer
  safe headroom from a free-memory percentage or a model file's disk size.
- [ ] Preserve meeting recording first and interactive ASR next. Under pressure, pause or boundedly
  requeue optional indexing, Dreaming, and other background inference. Resume when admission is
  safe; bound and cancel queued work when the client or source meeting is gone.
- [ ] Extend the existing Resource Monitor with Speech Runtime daemon and worker PID plus physical
  footprint fields. Keep totals deduplicated and display unavailable/stale values explicitly.
- [ ] Add policy tests for representative 8, 16, and 48 GiB budgets, plus cancellation, concurrent
  clients, restart, and stale health data. Report hardware and model measurements only after actual
  runs; policy simulations are not hardware measurements.

## Verification and build status

- [ ] Build and run focused quality, capture/restart, SpeechCast, Screenpipe, and memory-pressure
  checks on the exact revision that includes the changes. Add hosted coverage for checks that are
  too heavy or hardware-specific locally.

### 2026-11-30 checkpoint

- The integration branch starts from fork `master` `8e037e20`, includes upstream `master`
  `d0c7af34`, and selects the Speech Runtime model ID from its live catalog. The later fork update
  fixes from `codex/sparkle-fork-updates` were merged without replacing catalog-based selection;
  that source pull request remains open.
- Passed on source merge commit `746a193e`: `Scripts/tests/test_generate_appcast.py` (6),
  `test_release_installer.py` (11),
  `test_release_signing_boundary.py` (4), `test_ci_preflight.py` (43), and
  `git diff HEAD^ --check`. The Sparkle headless upgrade itself is configured for hosted CI and
  has not been run locally.
- A focused `xcodebuild test` attempt with `SpeechRuntimeEngineTests`, `ModelSettingsTests`,
  `ModelCatalogTests`, `UkrainianTranscriptionTests`, and
  `ProcessingPipelineAutomationGateTests` is still required. The existing local Rust 1.99.1
  toolchain and Apple targets are present, but the attempt did not reach compilation: SwiftPM was
  cloning uncached dependencies, `swift-collections` failed with an RPC reset/early EOF, and
  resolution remained at `FluidAudio`. No Swift test or app build is claimed. No local UI tests
  were run.
