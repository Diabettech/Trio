# Trio — project instructions for Codex

## Glucose smoothing: two smoothers, the UKF input follows Trio's own gap rule

Since 8 December 2026 (PR #1302 review) Smooth Glucose Value has a Smoother picker: Exponential
(default, upstream's double-exponential arithmetic in `ExponentialSmoother.swift`) or Adaptive (UKF).
The selected one writes `smoothedGlucose`, which oref doses from; the other runs and is logged.

The UKF core (`smooth()`, learned noise, persistence) is still the AAPS port and still matches the
Kotlin golden vectors and the Python `V4UKF` per call. Its input no longer matches AAPS, by the
user's decision of 8 December 2026: the UKF is fed only the readings after the newest gap of 12 min or
more (rounded, as the exponential smoother counts it), with readings 2 min or less apart averaged
(`GlucoseBucketing.recentWindow`). Gaps are never filled, and with fewer than 4 rows after a gap the
raw value floored at 39 is stored, as the exponential smoother does. The earlier three-way
Swift/Kotlin/Python full-history replay therefore no longer describes production input, and the AAPS
input-parity rule below (34 h, 5-min buckets) is retired.

What still binds: one persistent `sharedSmoother` (never a fresh instance per cycle, mistake #3), and
newest-first input (mistake #1). A change to the UKF input or to the write-back is checked by a
rolling per-cycle replay of real history through the Swift code, comparing the newest value with raw
and with the exponential smoother, before it is put on a dosing phone.

### Key files
- `GlucoseSmoothing/Sources/GlucoseSmoothingCore/UnscentedKalmanFilter.swift` — the core. Documented
  *"one instance carries the learned state across `smooth` calls"*; carries state, resets on
  `shouldResetLearning` (sensor change / >24 h gap / first call).
- `Trio/Sources/APS/FetchGlucoseManager.swift` — integration: `applyAdaptiveSmoothingAndStore` (reuses
  the lock-guarded static `sharedSmoother`; `resetSharedSmoother()` for tests), and
  `fetchGlucose(context:)` (34 h / limit 500 — **private to smoothing**; every other caller has its
  own `fetchGlucose`).
- AAPS reference: `Boost-AAPS-core/plugins/smoothing/src/main/kotlin/app/aaps/plugins/smoothing/UnscentedKalmanFilterPlugin.kt`;
  Python `V4UKF` in `Boost-AAPS-core/backtesting/scripts/2026-07-ukf-smoothing/repeatable/smoothers.py`.

## Work done (chronological)
- Ported AAPS UKF → `GlucoseSmoothingCore` (pure Swift package), behind the "Smooth Glucose Value"
  toggle (OFF by default). Rebranded user-facing name from "Kalman/UKF" → **Adaptive Smoothing**.
- Made Adaptive the **sole** smoother — removed the double-exponential smoother and the picker (reversed 8 December 2026: both are back, exponential the default).
- Per-call validation: 9 golden vectors + bit-exact Python parity (`UkfPythonParityTests`); then a
  665k-point three-way (Swift/Kotlin/Python, fresh instances) — all bit-exact.
- Found + fixed the production-behaviour bugs below.
- Production validation: **full 332,397-cycle persistent rolling replay at 34 h** — Swift (Trio) ≡
  Kotlin (real AAPS plugin) ≡ Python (V4UKF), 0 mismatches, max ~2.8e-11, step-by-step every point.
- **PR #1302** (`adaptive-smoothing` → nightscout `dev`). Parity fixes (persistence + 34 h) landed;
  **merged `nightscout/dev` in** (2026-07-16, merge `0663151cc` + build-fix `fbd1c5c1a`), resolved 4
  conflicts, and marked **ready for review** — now `mergeable: MERGEABLE`, only gate is maintainer
  review. Backtest write-up: `tim2000s/trio-ukf-backtest`.

## Mistakes made & lessons (do not repeat)
1. **Fed the UKF backwards.** Assumed fetch order was newest-first; `fetchGlucose` returns
   *oldest-first* → the UKF saw negative time-diffs, formed no segment, and copied raw (went inert).
   Fix: reverse before feeding. The core requires **newest-first**; `UkfOrderingRegressionTest` guards
   it.
2. **Smoothed chart line didn't refresh live.** `viewContext` stale cache (no auto-merge +
   `existingObject`). Fix: `viewContext.refresh(_:mergeChanges:)` in `setupGlucoseArray`.
3. **Declared "faithful" on per-call equivalence alone — and missed a real ~15 mg/dL production
   divergence.** Trio built a *fresh* filter every cycle, so learned state never persisted, while AAPS
   persists it. Per-call bit-exact tests could not see this. Fix: reuse a persistent instance.
   **Lesson: parity = the production method (rolling window + persistent state), not single `smooth()`
   calls. Always validate with the full rolling replay across all three implementations.**
4. **Used a 24 h window instead of AAPS's 34 h.** Fix: 34 h predicate; limit 350 → 500 to cover it.
5. **Kotlin full-history run OOM'd.** Mockito mocks retain *every* invocation for verification; over
   332k cycles (millions of logger/pref calls) that exhausts the test JVM heap. Fix:
   `mock<T>(stubOnly = true)`. Also: don't settle for a 30k subset when the full 332k is the ask — it
   is doable.
6. **The `dev` merge silently broke the app build — SwiftPM tests still passed.** dev's glucose refactor
   removed the class-level `private let context` property, so both `applyGlucoseSmoothing` call sites
   failed with `cannot find 'context' in scope`. The `GlucoseSmoothing` package + its tests still built
   fine, hiding it. Fix: create a fresh `CoreDataStack.shared.newTaskContext()` per call (dev's own
   pattern). **Lesson: after merging dev, always do a full sim app build — package tests alone can't see
   an app-target break (same shape as mistake #3).**
7. **`GlucoseSetup.swift` mistake-#2 fix is now superseded by dev.** dev replaced the manual fetch with
   an `NSFetchedResultsController` (`glucoseController`) whose viewContext is fed by CoreDataStack's
   persistent-history merge (`viewContext.mergeChanges(fromContextDidSave:)`) — so the manual
   `viewContext.refresh` hack was dropped in the merge, not lost. Live smoothed-line surfacing now rides
   that path. (Verified wired in code + smoothing runs/persists live; the happy-path live chart tick was
   blocked only in a cross-model **test** container by a dev-side `134501` history-token gap — not this
   PR's code, not a production path.)

## Parity status
- **Per-call algorithm** — ✅ bit-exact (golden vectors + Python parity + full 332k three-way).
- **Cross-cycle persistence** — ✅ reuse a single instance (`sharedSmoother`).
- **34 h window** — the fetch is still 34 h / limit 500, but the UKF uses only the readings after the newest gap of 12 min or more (8 December 2026).
- **Across-restart persistence** — ✅ core `PersistedState`/`restore(_:)` (unit-tested) +
  `FetchGlucoseManager` UserDefaults save/load. **Build-verified (full sim build) + soak-verified**:
  emulator soak on live Nightscout showed `learnedR` saved (25→20.48), and after a terminate/relaunch
  the value resumed from disk (20.4758→20.4757, not reset to 25) — restart persistence works live.
- **Sensor-change reset** — ✅ core `sensorChangedSinceLastCall` hook wired via
  `notifySensorChange()`, fired from `PluginSource` `.sensorStart`. Build-verified; the reset path
  compiles + runs, though no sensor change occurred during the soak to exercise it end-to-end.
- **Bucketing** — retired 8 December 2026. Neither AAPS bucketing nor raw 34 h smoothing is used; see the section at the top.

## Build/validation environment notes
- The LoopKit family is now provided via **git submodules** (not `Carthage/Build`). After merging dev,
  run `git submodule sync && git submodule update --init --recursive` (the dev merge added
  `EversenseKit` and moved `MedtrumKit`), then the full sim build succeeds:
  `xcodebuild -workspace Trio.xcworkspace -scheme Trio -destination 'platform=iOS Simulator,id=<sim>'`.
  Verified 2026-07-16 on iPhone 17 sim (Xcode 26.6). The `GlucoseSmoothing` package and the
  backtest harnesses build standalone (SwiftPM). Kotlin harness runs via
  `./gradlew :plugins:smoothing:testFullDebugUnitTest` (JAVA_HOME = Android Studio JBR).
- Validate builds by "** BUILD SUCCEEDED **" + raw exit 0; scheme "Trio Tests" runs TrioTests; do NOT
  pass `CODE_SIGNING_ALLOWED=NO` for hosted tests (strips the keychain entitlement → fatal error).
