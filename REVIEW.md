# REVIEW.md

The checks a change to this repository is reviewed against before it is committed. This is the
Boost-in-Trio port: Trio with the AndroidAPS Boost algorithm run as a mode-gated second pass over
the oref determination, and with Adaptive Smoothing (the UKF port) in the glucose path. Each item
is written so that a reviewer can test a diff against it and name the item a finding breaks.
Findings are labelled important (fix before commit), nit (optional) or pre-existing (present before
this change; record it, do not block on it).

The tiers and the checks each tier requires are set in the global instructions and summarised here
for this repository. The incident record is spread across CLAUDE.md (mistakes 1 to 7, smoothing),
`BoostPort/docs/AUDIT.md`, `BoostPort/AUDIT_2026-06-28.md` and the commit messages of the Boost
line; the table at the end maps each incident to what now catches it.

## Tiers in this repository

High: anything that can change a dose, a safety limit or whether the loop runs.
`BoostPort/BoostV5Core/Sources/**` (the V5/V6 engine, DynISF, safety gates, caps, tranche, primer,
auto-config, sleep detector, night mode and activity classifier), `Trio/Sources/APS/**` (the
override seam in `OpenAPS/OpenAPS.swift`, `APSManager.swift` including `performBolus` and the
auto-config wiring, `OpenAPSSwift/**` including `DetermineBasal/` and `Boost/`,
`FetchGlucoseManager.swift` and `Storage/GlucoseStorage.swift`, since the smoothed value is what
the algorithm reads when smoothing is on), `GlucoseSmoothing/**`, `trio-oref/**`,
`AlgorithmPackage/**`, `Trio/Resources/boost/*.json` (the two bundled models),
`Trio/Sources/Services/HealthKit/BoostActivityMonitor.swift` (it feeds the gate and the inactivity
raise), `Trio/Sources/Models/Preferences.swift` where a default or decode clamp of a dosing key
changes, `DeviceDataManager.swift` (it syncs Max Bolus to the drivers), the pump and CGM
submodules (`OmnipodKit`, `MinimedKit`, `DanaKit`, `MedtrumKit`, `RileyLinkKit`, `AccuChekKit`,
`RoundWhiteDiscKit`, `G6SensorKit`, `G7SensorKit`, `TandemKit`, `SyaiKit`, `LibreTransmitter`,
`LibreLoop`, `EversenseKit`, `dexcom-share-client-swift`, `LoopKit`, `LoopAlgorithm`) including a
change of pinned commit, and any `Trio.xcodeproj/project.pbxproj` change that adds or drops a source in those paths. Before
commit: `cd BoostPort/BoostV5Core && swift test`, `swift test --package-path GlucoseSmoothing` for
the smoothing path, `swift test --package-path AlgorithmPackage`, a full simulator build of the
`Trio` scheme, the checklist, a replay against real history when behaviour changes (items 23 to 25)
and a fresh-context review of the diff. Before an installable build is handed over: the full
simulator build and the hosted `Trio Tests` scheme, with the previous build named as the way back.

Medium: code that runs on the device without changing a dose. Settings views under
`Trio/Sources/Modules/**`, reason-string telemetry, Nightscout upload, the watch app, complications
and Live Activity. Unit tests where they exist, the checklist, and the full simulator build.

Low: `BOOST.md`, `BoostPort/docs/**`, `BoostPort/ARCHITECTURE.md`, `BoostPort/sim/**`, the replay
test harnesses under `Tests/BoostV5CoreTests/Replay/`, READMEs and CLAUDE.md. The analysis
checklist in the global instructions and items 23 to 27 below.

## Dosing path

1. Every dosing-affecting change is gated on `boostMode == .active`. With the mode `Off` or
   `Shadow` the determination (units, rate, insulinReq, forecasts) is byte-identical to stock
   Trio. No test asserts this; the reviewer checks each new branch for the gate.
2. New dosing logic ships default off or shadow-only, reaches Active only after its shadow output
   has been looked at, and in shadow is computed from the Boost-flavoured determination rather
   than the stock one, so the logged would-be dose predicts what Active would do.
3. The commit message of a high-tier change states its direction (adds insulin, removes insulin,
   or neither), as the October 2026 port commits do. A change that adds insulin or removes a limit
   names the AAPS commit it matches and the evidence for it.
4. Safety limits only tighten unless a removal is matched to AAPS and justified in the commit: the
   minGuardBG hard gate, the non-finite-input hard gate in `SafetyGates.applyPhase3`, the composed
   floor's fail-closed TBR gate (TBR<63 below 2.0% and TBR<70 below 3.5%, at least 1000 readings),
   the auto-config TBR raise-guard (no cap raise applied above 4% time below 70), the post-rescue
   caps and rebound guard, the non-meal cap at the base dose, the rolling 60-minute cumulative SMB
   cap, the tranche ceiling and the overnight gate. A statistic or a learned value never overrides
   one of them.
5. The override honours the user's SMB-off levers through
   `DosingEngine.smbHardDisabledByUserLevers`, and the automatic SMB still passes the Max Bolus
   clamp in `APSManager.performBolus`.
6. A claim that a safety property is absent is scoped to the layer that was read. Max Bolus for
   automatic boluses is enforced in `performBolus` and, independently, in some pump drivers
   (OmnipodKit's `OmniPumpManager.enactBolus` refuses an amount above `state.maxBolusUnits` at the
   pinned commit), and the drivers differ from one another. Read the submodule at its pinned
   commit before saying a driver lacks a check.
7. The bolus-calculator what-if path (`simulation: true`) writes no Boost state and skips the V5
   second pass. A new store write or ring-buffer push is checked against that flag.
8. Boost state is read and written through the atomic `mutateState`, never a separate load and
   save, so an overlapping scheduled loop and post-bolus determination cannot both act on the same
   state.
9. Every Boost preference has the AAPS key's default, and its slider and its clamp on decode in
   `Preferences.swift` both use the AAPS key's range, so an imported or corrupted settings file cannot
   feed an out-of-range value or a zero divisor to the engine. `BoostSettingsAapsTests` checks the
   defaults and the decode clamps against a table produced by `BoostPort/scripts/aaps_boost_settings.py`
   at the synced AAPS tag, and fails on a Boost field that is in neither the table nor its Trio-only or
   state lists; the slider ranges are checked by eye against the same table.
   Auto-config may seed a cap only while the per-knob user-touched flag is unset. The one exception is
   Re-run auto-config, which the person previews and confirms: it sets a cap at its default from history
   even where the flag is on, and clears the flag on the caps it writes (`AutoConfigRerunTests`).
10. A window meant as a duration is expressed in wall-clock time, not in invocations or cycles,
    since the loop cadence varies between one and five minutes. The ML lag buffer is the exception:
    its six lags stay at five-minute spacing, which is what the model was trained on, and entries
    older than 35 minutes expire.
11. No training or fitting runs on the device in the dose path. The two LightGBM models in
    `Trio/Resources/boost/` stay byte-identical to the AAPS export, and a model update changes the
    feature builder and the model in the same commit. The learned aggregates (`SleepHistoryTracker`,
    `MealTimeLearner`) stay bounded as they are; the learned wake may only move later.
12. The sleep detector and the activity snapshot are advanced from the loop, not only from
    HealthKit callbacks, and a missing, sparse or frozen heart rate is read as no signal. The
    inactivity raise, which adds insulin, needs the gate open, heart rate in zone 1 when heart-rate
    integration is on, and the person neither asleep nor inside the night window nor in a lie-in.
13. Parity is measured against the AAPS build the developer runs, named by branch or commit in the
    commit message, not against upstream AndroidAPS. A deliberate divergence from the Kotlin goes
    in its own commit after the faithful port and is recorded in the differences section of
    `BOOST.md`. At every AAPS sync: rerun `aaps_boost_settings.py` at the new tag (exit status 0 means
    every numeric and on/off AAPS Boost key is mapped or listed as not ported; it lists the String
    keys, such as HH:mm times, for checking by hand) and paste its table into
    `BoostSettingsAapsTests`; then compare auto-config, the dosing host around the engines and the
    settings and help texts with the tag, and either fix each difference or record it in `BOOST.md`
    with its direction for insulin. A feature the port leaves out on purpose is checked at every place
    AAPS uses it (onboarding, re-derivation, Reset, Re-run, the screens and the help texts), not only
    where AAPS computes it.

## Adaptive Smoothing

14. The smoother is the single persistent `sharedSmoother`; nothing constructs a fresh
    `UnscentedKalmanFilter()` per cycle. Guard: `no-fresh-ukf.sh`, a PreToolUse hook that
    blocks the edit. The copy under `.codex/hooks/ukf/` is tracked; the one under `.claude/hooks/ukf/`
    is git-excluded, so a Claude session in a fresh clone does not have it. `UkfPersistenceTests`
    covers the core's carried state.
15. Input to the UKF is newest-first and limited to the readings after the newest gap of 12 min or
    more, with readings 2 min or less apart averaged (`GlucoseBucketing.recentWindow`); gaps are never
    filled, and fewer than 4 rows after a gap stores raw floored at 39. Guards: `UkfOrderingRegressionTest`
    for the order, `GlucoseBucketingTests` for the window, `ExponentialSmootherTests` for the exponential
    smoother's arithmetic, which from the merge of nightscout main 1.1.0 (21 December 2026) is logged
    for comparison and no longer feeds oref.
16. A change in the smoothing input or write-back is checked by a rolling per-cycle replay of real
    history through the Swift code, comparing the newest value with raw and with the exponential
    smoother, before it goes on a dosing phone. Per-call golden vectors, `UkfReferenceOutputTests` and `StepRampTests`
    cover the core only. The merge of nightscout main 1.1.0 on 21 December 2026 is such a change: the
    smoother picker went, the UKF feeds oref and Boost whenever Smooth Glucose Value is on, and its
    input stops at the newest 38. (The three-way AAPS parity replay applied while the input matched AAPS; it
    was retired on 8 December 2026.)

## Builds and merges

17. Since upstream's November 2026 move to synchronized folders, Xcode compiles every file under
    `Trio/`, `TrioTests/`, the watch app folders, `Model/` and `LiveActivity/` without a project
    entry, so a file there must not be given a file reference in `Trio.xcodeproj/project.pbxproj` (it
    would be compiled twice; a membership exception, to add it to another target, is fine). A new source file under `BoostPort/BoostV5Core/Sources/` or
    `GlucoseSmoothing/Sources/`, outside those folders, is added explicitly to the Trio target, and
    no file carries `import BoostV5Core`, because the core is compiled into the Trio target.
18. Build success is read from `** BUILD SUCCEEDED **` and xcodebuild's own exit code, never
    through a pipe. Package tests passing is not an app build: a change touching the app target is
    built with the full simulator build before commit, and a commit message says so when it was
    not.
19. After merging nightscout `dev` or `main`: `git submodule sync && git submodule update --init
    --recursive`, the full simulator build, `swift test --package-path AlgorithmPackage`, and the
    hosted `Trio Tests` scheme.
20. Hosted tests run without `CODE_SIGNING_ALLOWED=NO`, which strips the keychain entitlement.

## Repository and publishing

21. `origin` (the fork) is public and the Boost branch tracks it, so every push publishes. Files
    are staged by explicit path, and every staged file passes
    `~/StudioProjects/Boost-AAPS-core/backtesting/scripts/tooling/anonymise_check.py`. Cohort
    names, emails, tokens, Nightscout URLs and site hosts never appear; the developer's own name
    may.
22. Replay fixtures (`BoostPort/**/Fixtures/*.ndjson`) and soak data hold real glucose and insulin
    records and stay git-ignored; a simulator seed patch carrying a Nightscout URL or secret is
    applied for a build and reverted, never committed.

## Analysis and replay

23. The replay suites run with `swift test -c release`; in debug they take long enough over the
    fixture to look hung.
24. Each replay assertion is scoped to the reference build it validates and its per-user settings
    (the insulin divisor per profile, the Aggression knob per user) are fitted from the record, not
    assumed. A residual is classified as a missing input, an opt-in lever or a genuine
    port-against-reference difference before it is called a port defect.
25. A port-against-AAPS soak names what differs before it compares totals: the Boost and SMB
    settings in force on each side, the loop interval, treatments and temp targets not
    downloaded, and the absence of step and heart-rate data in the simulator. Auto-config values
    derived from the soak's own history are an artefact of the soak, not a setting.
26. Nightscout devicestatus records a decision whether or not it was delivered and holds some loops
    twice; it is deduplicated before counting and is not read as delivered insulin.
27. Absolute insulin figures are not pooled across the developer's insulin concentration changes
    (4 August 2026 12:25 and 17 October 2026 16:18), and cross-user unit comparisons are flagged.

## Incident record and what catches each

| Incident | Caught by |
|---|---|
| UKF fed oldest-first, so the filter copied raw values (CLAUDE.md 1, `cc9254a30`) | Item 15, `UkfOrderingRegressionTest` |
| Fresh UKF per cycle, about 15 mg/dL divergence invisible to per-call tests (CLAUDE.md 3) | Item 14, `no-fresh-ukf.sh` hook; item 16 |
| 24 h smoothing window instead of 34 h (CLAUDE.md 4) | Item 15; nothing automated |
| Smoothed chart line did not refresh (CLAUDE.md 2) | Superseded by dev's fetched-results controller; nothing specific |
| `dev` merge broke the app build while package tests passed (CLAUDE.md 6) | Items 18 and 19 |
| AlgorithmPackage stopped compiling after the dev merge (`bdcf8bacd`) | Item 19 |
| Composed-floor wiring never compiled: missing pbxproj entry, `import BoostV5Core`, argument order, hidden by a piped exit code (`bf4834c8e`) | Items 17 and 18; `ComposedFloorTests` for the gate decision |
| Auto-config file missing from pbxproj and wrongly imported (`8209f6134`) | Item 17 |
| Upstream's PumpStatusStorageTests "A suspend and resume are stored in order" failed once in a full serial Trio Tests run on 29 November 2026 (two rows in swapped order) and passed 6 of 6 alone, three times on boost-step-feeds and three on boost-in-trio 3c58898a6: a flake under load, not Boost. It failed the same way once more on 16 December 2026 in a full run on a Boost-only change and passed 3 of 3 alone, and again on 19 December 2026 in a full run on a change of setting names only (passed 3 of 3 alone), and on 21 December 2026 in a full run on the merge of nightscout main 1.1.0 (passed 3 of 3 alone) | Pre-existing; nothing yet. Run alone before calling a failure in it real |
| Reset auto-config values left a lowered tranche release threshold where AAPS puts it back to 0.48, because Trio does not derive the threshold and the port left it out of Reset too; found by a tester, 16 December 2026. An audit the same day found the primer route defaulting on against AAPS off, tranche and step ranges different from AAPS, and 14 Boost settings read from the file with no range | Items 9 and 13; `BoostSettingsAapsTests`, `AutoConfigRerunTests` "testResetPutsALoweredTrancheThresholdBackAndLeavesARaisedOne" |
| The primer's temp basal was set while the SMB-off levers applied, and was measured from the unscaled profile basal; found by the audit against AAPS 6.4.4, 16 December 2026, with a Trio-only rule keeping an unrecorded temp-basal primer route | Item 13 (the audit at each sync); `Boost630Tests` testPrimerRouteTightensAtOnceAndLoosensAfterTwoWindows for the route; nothing automated for the two seam changes |
| Auto-config's dose history was the last 24 hours where AAPS reads 14 and 28 days (`getPumpHistory()` fetches `pumpHistoryLast24h`), and its reader carried no SMB flag, so every SMB counted as a manual bolus; found by the same audit | Fixed 16 December 2026 (`APSManager.boostPriorHistory`, with boluses by their SMB flag and the median of daily totals); `BoostV5AutoConfigTests` testDailyTotalsTakeTheLastRecordOfEachDayAndLeaveOutEmptyDays for the daily totals, nothing automated for the Core Data read. Item 13's audit at each sync compares the history read with AAPS `gatherProfile` |
| Hosted Boost tests read the host app's live activity snapshot, 8 December 2026: `BoostV1DeterminationTests` "The V1 tiers see the set Boost max IOB" failed every run after about 01:00, because the simulator's own sleep detector wrote a SLEEPING snapshot dated now, and the 30-minute freshness check (`now.timeIntervalSince(snap.updatedAt) <= 1800`) accepts a snapshot dated after the test's fixed October clock, so the gate closed on `sleep`. Setting the snapshot to nil in the test did not clear it. It passed again at 09:40 | Fixed 15 December 2026: a snapshot is fresh only within 30 minutes either side of the clock (`BoostActivitySnapshot.isFresh`), and setting it to nil clears it; `BoostLieInStepFeedTests` "A snapshot is fresh within 30 minutes either side of the clock, and nil clears it". A Boost-tier test that fails at night is still checked against the gate's `closedBy` before it is called a fault |
| Upstream moved the app to synchronized folders (nightscout dev, November 2026); the 29 November sync kept explicit entries only for the 24 BoostV5Core and 3 smoothing sources (`b57796a35`) | Item 17, by hand; the package build compiles the core directory whole, so only the full simulator build (item 18) catches a core file missing from the project |
| Ported against upstream AAPS rather than the running build: stale v9 hypo model, HR-only sleep detector, a boost window prototyped and reverted (`AUDIT.md`, `9e54a08da`) | Items 11 and 13 |
| What-if previews mutated persisted Boost state (`71b9c9941`) | Item 7; no test |
| Sleep detector advanced only on HealthKit callbacks, so night suppression lapsed (`57d8e1777`) | Item 12; no test |
| Shadow fed the engine a stock determination, biasing would-be doses (`0863f3f1e`) | Item 2; no test |
| Override ignored the user's SMB-off levers; NaN inputs passed the hard gates (`760e33689`) | Items 4 and 5; no test names either |
| Lost update between overlapping loops could re-fire a CONFIRMED SMB (`e72d9ac25` D3) | Item 8 |
| Out-of-range Boost preferences accepted on decode (`e72d9ac25` D6, `760e33689` M1) | Item 9 |
| Auto-config could raise a dosing cap without consent (`f8780ec38`) | Item 9 |
| Boost settings did not persist past the settings screen (`17f4dd164`) | Nothing yet |
| HealthKit access never requested, so activity inputs were silently neutral (`49e2dd1fc`) | Nothing yet |
| V6 override in IDLE out-dosed the base engine (`92f75b34e`) | Item 4, `V6OverrideCapsTests` |
| Inactivity raise during elevated-HR exercise and during sleep (`b1e939fa7`, `3a4a287fd`) | Item 12, `ActivityClassifierTests` |
| Frozen heart rate read as real; learned wake drifted earlier (`d429a6087`) | Items 11 and 12, `FrozenHrAndWakeNudgeTests` |
| ML ring buffer carried pre-gap snapshots across breaks (`9b9b09251`) | Item 10, `BoostMlFeatureBuilderTests` |
| Meal-state ages and ML null streak counted invocations (`2214db21d`); lag slot never advanced on a one-minute feed (`08e41c814`) | Item 10, `RedriveTests`, `BoostMlFeatureBuilderTests` |
| Implausible TDD produced an ISF that stopped dosing for 3.5 h (`7a2dbb477`) | Item 4, `DynIsfTddGuardTests` |
| Boost gate open all night with night mode off (`d355736c0`) | Item 4, `BoostGateTests` |
| Confirm-tranche release landed outside every other cap (`8857f016f`) | Item 4, `ConfirmTrancheTests` |
| A Trio-only basal-minutes clamp held every Boost dose to 0.27 to 0.40 U (`133bdbbfa`) | Items 3 and 13; the `trio-boost-soak` comparison found it |
| Replay harness scope gaps read as port defects (`514069d81`) | Item 24 |
| Flaky settings test from DeviceDataManager rewriting the preferences file (`b3b708c02`) | Nothing specific; found by repeated full-suite runs |
| Soak auto-config derived from the soak's own clamped history (`trio-boost-soak` round 2) | Item 25 |
| Swinject resolver race crash in `HomeRootView.swift` during the soak, unrelated to Boost | Pre-existing; nothing yet |
| An audit called the iOS automatic microbolus unbounded by Max Bolus, having read only the app | Item 6 |
| Upstream's unit-test workflow runs only for the nightscout owner, so the fork has no CI gate; the `trio-fork-compliance` gate is not installed in this checkout | Nothing yet; items 18 to 20 by hand |
| A hidden Boost max IOB at its 1 U default held every daytime Boost SMB to 0 U from 1 U on board until onboarding copied max IOB into it | `BoostV1DeterminationTests`: the default follows max IOB up to 12 U, a set value is a limit in V6 and in V1's tiers, and a pre-change file migrates to 12 once |
| Re-run auto-config (6.3.4) sets a cap at its default even where the slider-set flag is on, by design, since the person confirms it | Item 9; `AutoConfigRerunTests` (a flagged cap at its default is set; the TBR guard holds the caps and the cumulative cap) |
| Auto-config read the newest 6,000 or 12,000 glucose readings, so a one-minute CGM showed about 4 days and onboarding never ran | Nothing yet; the reads have no count limit |
| Time-below-range is counted per reading, so a window spanning a 5-minute to 1-minute CGM change weights the 1-minute days five times | Pre-existing; nothing yet |
| Without an HR feed the sleep detector qualified on the clock 90 min before night start and held it, so the evening meal ran as SLEEPING (found on an AAPS user, AAPS `ecaad5ec6b`; the same code was in Trio) | `SleepNoHrFeedTests`; each test fails against a mutant removing its part |
| Re-derivation in Trio did not clamp a knob to its setting's range, as the Kotlin does; the decode clamp on the next read was what held it, so a confirmed cap of 7.0 U could be written and used as 8.75 U | Fixed 16 December 2026: every tracked setting is held to its range (`RedriveTests` testReDerivationHoldsACommittedCapItWouldCarryPast5To5, testReDerivationHoldsAConfirmedCapItWouldCarryPast7_5To7_5, testReDerivationHoldsAggressionAndHypoCautionToTheirRanges) |
| The primer was sized as primer / committed cap, which stops being the policy fraction once the primer is held to its 2.5 U maximum, so it would fall while the cap rose (AAPS `9bb6404df2`) | `RedriveTests` testThePrimerFollowsARisingCommittedCapAtThePolicyFractionNotTheClampedRatio and testReDerivationHoldsThePrimerToItsOwnMaximum |
| Trio's onboarding sized the primer from the operative committed cap, where the Kotlin writes the derived primer, so a kept hand-set cap gave a larger primer than AAPS (cap 5.0 U, derived 2.0 U: Trio 2.5 U, AAPS 1.5 U) | Fixed 16 December 2026: onboarding writes the derived primer (`BoostV5AutoConfigTests` testOnboardingWritesTheDerivedPrimerWhateverCommittedCapIsKept) |
| Re-derivation's primerAtStart lists cap x fraction without the 2.5 U maximum, so a primer held at 2.5 U with no ledger entry reads as set by the person and is frozen (shared with the Kotlin) | Not a defect: both writers record what they write (APSManager passes BoostRedriveStore.recordWritten), so it needs a lost ledger (a reinstall, or preferences.json imported without the UserDefaults ledger), and freezing then holds less insulin. Left in parity with AAPS, agreed with the AAPS session 18 November |
| A steps wake carried its step history and HR streak into the awake state, where AAPS starts them empty (`SleepStateDetector.kt` 687), so the steps that ended one sleep could end a return to sleep within the hour with no new movement. Trio was awake where AAPS slept on 331 of 550,467 replayed cycle-scenarios, never the reverse; Trio now follows AAPS, agreed with the AAPS session 18 November | `SleepStepsWakeResetTests` (fails against the old code); `SleepNoHrReplayParityTests` with `SLEEP_NOHR_PARITY_DIR` from `trio-boost-v1-parity` `scripts/sleep_no_hr_dump.py`, every cycle against the Kotlin |
| The first committed cap comparison used Python's `round`, which disagreed with Trio on 27 of 502 cohort windows at half-cent values; Trio and the Kotlin both round half up (`Math.round`) | `CommittedCapReplayParityTests` with `COMMITTED_CAP_PARITY_FILE` from `scripts/committed_cap_dump.py`, which rounds as the Kotlin does |
| Upstream's WatchLogIngestTests "Overlapping batches arriving together are stored once" stored 60 of 80 entries once in a full serial Trio Tests run on 18 November and passed in three isolated reruns and in the same day's earlier full run; three concurrent ingests, so probably an upstream race, not Boost code | Pre-existing; nothing yet. It fails the weekly upstream sync gate safe (no push) when it recurs |
| HealthKit cannot be read while the iPhone is locked, and every failed step query read as 0 steps in a snapshot that still counted as fresh. With HR integration off (the default) a locked phone outside the night window was classified INACTIVE and the profile raised to 130%, so a walk with the phone locked in a pocket added insulin. AAPS's `StepFeed` availability guard (6.2.0, `36a81e3f0f`) had never been ported. Reported by the user 20 November | `ActivityClassifierTests` testNoInactivityRaiseWhenTheStepFeedIsUnavailable (fails without the guard: inactive, 130%); `BoostStepReadTests` (hosted) holds that a locked read is unavailable and an empty window is 0 steps (fails when every error reads as data) |
| HealthKit hides a denied read, so with step access refused or Motion & Fitness off every window is `errorNoData`, 0 steps with the feed counted available, and INACTIVE can raise the profile to 130% all day with HR integration off. Found in review of the step-feed change, 20 November | Pre-existing; nothing yet |
| The reason uploaded to Nightscout stated V1's dose ("Microbolusing 1.4U") first and V6's, which was delivered, only at the end as `wouldSMB`, so user R's family read V6 replacing V1 as the loop underdosing (30 November). The same day an analysis read the database column `v1_units` as V1's dose; for Trio records it holds the delivered SMB | `BoostRecordTests` summary tests (the summary leads with the given dose and names V1's as "standard dose"); the database column is not fixed, since the extractor is outside git: V1's dose for Trio is the "Microbolusing" or "Standard dose" figure in the reason, or `openaps.suggested.boost.dose.v1SmbU` from this change |
| Default-to-permissive dosing inputs (the pattern behind C17, found across the core on 30 November 2026): an input that guards insulin had a default that let the insulin through, so a caller that left it out got the unguarded behaviour with nothing failing. `ActivityInputs` defaulted the Boost gate open, the step feed available and the night-window, sleep and lie-in exclusions off; `V5Inputs` defaulted asleep and the post-rescue window off, the V1 bound and the hypo risk absent, and the profile-switch, pump-suspend and announced-meal triggers off; `V1Inputs` defaulted the 45-minute low to 999, the hour's SMB volume to 0, the cumulative cap to 1.5 U, the tight-ramp cap and the ML models absent, and flat glucose and the time since the last SMB to fixed values; `NightModeInputs` and `BoostV5Adapter.nightMode` defaulted the lie-in off; `BoostV5Adapter.run` defaulted the announced-meal bolus, the pump suspend and the override identity to none. Every production caller already passed the real value, so nothing changed in dosing | These parameters have no default, so the compiler rejects a caller that omits one; `RequiredDosingInputsTests` reads the core initialisers and fails when a default is put back (checked by adding one). Not covered: the `BoostV5Adapter` parameters (compiler only), and defaults left for a decision: `V5Inputs` `sensorQualityOk` (true, never passed by the adapter), `riskAtProjectedIob`, `loopSuspended` and `timeJumpMinutes`, and the internal engine calls (`MealHypothesisEngine.step`, `resetIfNeeded`, `Phase3Inputs`), whose only caller passes every value |

The rows below are the AAPS Boost dosing defects released to users in 2026 (the case series in
`ai-in-osaid-development/data/case_series.csv`), as each applies to Trio, added on 30 November 2026
with the settings matrix. `BoostConfigurationMatrixTests` (core, blocks b to f) and
`BoostSettingsMatrixTests` (hosted, block a) check each rule over every combination of the inputs
that differ between people; `ai-in-osaid-development/scripts/trio_matrix_mutations.py` puts each
defect back into the core and records which block fails.

| Incident | Caught by |
|---|---|
| C1: Boost dosing keys read through Simple Mode returned the factory default, so max IOB read 1.0 U whatever was set | Not applicable as such (Trio has no Simple Mode). The analogue, a Boost setting read from preferences.json as its default (a key missing from the hand-written decoder, the wrong type or key, or a clamp excluding ordinary values), is block a, `BoostSettingsMatrixTests`; no mutation run covers it |
| C7: two V1 tiers applied no fast-carb scale after rescue carbohydrate, so a collapsed ISF gave 6.7 U in 25 min and a second low | Nothing in the default runs. `BoostV1ParityTests` compares the V1 engine, fast-carb rebound included, with the Kotlin when the `trio-boost-v1-parity` fixtures are present and skips without them; `PostRescueReboundScaleTests` pins the curve only |
| C8: auto-config treated any stored value as user-set and had one global done flag, so knobs saved at their default never received a suggestion | `BoostV5AutoConfigTests` testKnobPersistedAtFactoryDefaultDoesNotBlockSuggestion and testFieldCaseRegressionFlagConsumedKeysAtDefaultsCapsGetApplied (per-knob resolution; caps also need the user-touched flag) |
| C9: the ML ring buffer supplied pre-gap snapshots after a break | Item 10, `BoostMlFeatureBuilderTests` (the row above for `9b9b09251`) |
| C10: the hypo-rebound auto-cancel removed a person's own Activity temp target, taken for Boost's recovery target | Not applicable: Trio's Boost never cancels a temp target, and from 15 December 2026 sets its own only when none is running (BOOST.md) |
| C11: an announced meal received the 1.8x CONFIRMED shot on an insulin requirement that already netted the pre-bolus | `MealAnnouncedTests` |
| C12: the Boost gate stayed open all night for people with night mode off | `BoostGateTests`; matrix block b (testMatrixB_GateClosedOvernightAndWhileV6Sleeps), which fails with the night-window clause removed |
| C13: the 72 mg/dL pre-meal target applied while SLEEPING or PRE_SLEEP and under a person's temp target | `BoostGateTests` testPreMealTargetBlockedReasons; matrix block d (testMatrixD_PreMealTargetOnlyAwakeByDayWithoutTargetsRescueOrRecovery) |
| C13, Trio gap 1 (found 30 November 2026): the pre-meal target was not withheld in the post-exercise recovery window, as AAPS withholds it (`inRecovery`) | `BoostPreMealTargetTests` recoveryBlocks (hosted, the input wiring) and `BoostGateTests` testPreMealTargetBlockedInPostExerciseRecovery, both of which failed with the new inputs passed but not yet used; matrix block d |
| C13, Trio gap 2 (found 30 November 2026): only a temp target counted, so a Trio override target was replaced by 72 mg/dL | `BoostPreMealTargetTests` overrideTargetBlocks (hosted) and `BoostGateTests` testPreMealTargetBlockedUnderAnOverrideTarget, both of which failed with the new inputs passed but not yet used; matrix block d |
| C14: the primer's temp basal replaced a protective zero or low temp that V1 left running with no rate returned | The decision is now `PrimerTempBasal` in the core, used by `OpenAPS`; `PrimerTempBasalTests`; matrix block e (testMatrixE_PrimerNeverReplacesAProtectiveTemp), which fails with the running-temp check removed |
| C15: with HR integration on, a missing or stuck heart rate let the inactivity raise through | `BoostGateTests` testHrIntegrationOnNoUsableHrWithholdsRaise, `FrozenHrAndWakeNudgeTests`; matrix block c (testMatrixC_InactivityRaiseNeedsGateStepsWakefulnessAndRestingHr), which runs the frozen-HR check as the activity monitor does |
| C16: one AWAKE cycle after a boundary exit reopened the inactivity raise and the gate | `BoostGateTests` boundary-exit tests; matrix blocks b and c, against an expected hold computed in the test from a written-out 15 minutes, not from `sleepSignals` or `boundaryExitHoldMin` |
| C17: without an HR feed sleep started 90 min before night start and the hold kept it through the evening meal | `SleepNoHrFeedTests`; matrix block f (testMatrixF_WithoutAnHrFeedSleepNeverStartsBeforeNightStart). `hrFeedPresent` is now a required argument of `SleepDetectorInputs`, so a new caller cannot take the defective default; `stepsAvailable` (the lie-in hold on unread steps) became required in the same way when boost-step-feeds was merged, 4 December 2026 |
| C18: Boost's own recovery temp target switched Boost off under the high-target rule | From 15 December 2026 Trio's Boost sets its own recovery target and is exempt from the high-target rule under it: `BoostRecordTests` "Boost's own recovery target keeps Boost on", `RecoveryTargetTests` |
| Flake, 30 November 2026: `WatchLogIngestTests` "Overlapping batches arriving together are stored once" got 60 messages for 80 once in a full hosted run on boost-safety-matrix; it passed three times alone on that commit and alone on the commit before the change (3c58898a6), and the branch does not touch watch-log ingest | Not a flake: each received file queued its store inside a detached task, so a later batch could be stored first and its high-water seq filtered out the earlier one (seen again 10 December 2026, 60 for 80). Batches now queue in arrival order in `receive()`; the test calls `receive()` three times in a row and checks each returned store is already the queue's tail, so moving the queueing back into the task fails it every run |
| 16 December 2026, a tester's log: seven loops started and never finished and one took 255 s, at 45 to 54 mg/dL, with a 0 U/h temp basal running. The loop waited without limit on the Boost activity refresh; HealthKit's step and heart-rate observers queued a refresh per callback (3,273 in two minutes with the iPhone locked) and no read had a time limit. The log does not show which of the refresh and the three unlogged steps before it (profiles, current temp basal, autosens) held six of the seven | From 17 December 2026 the loop waits 5 s and then uses the last snapshot, each HealthKit and pedometer read counts as failed after 3 s, and the observers are removed: `BoostReadLimitTests`, which tests the limit function alone. Nothing tests that the loop's call site or the nine read sites use it, that no observer calls the refresh, or bounds the three steps before the refresh and the refresh's own Core Data reads and recovery-target write; the reviewer checks any new await in `determineBasal`'s path for a limit |
| Released up to Boost 6.4.5.1 (a tester's log, 31 December 2026): the velocity-budget floor had no exercise test, so a person classed as exercising was given 0.5 U twice while the standard engine wanted nothing, and the full 0.5 U was available in the recovery window where the meal budget is halved | `VelocityBudgetFloorTests` (`testNoFloorInExerciseAndHalfInTheRecoveryWindow`). Review check: a floor that can dose above V1 tests exercise and the recovery window. Nothing tests the wiring of the two flags through `BoostV5Engine.decide` |
| Released up to Boost 6.4.5.1 (the same log): the loop that ended an exercise bout made its profile before the activity refresh set Boost's recovery target, so it dosed to the profile target (80 mg/dL where the recovery target was 125) with no recovery limit on the SMB or the temp rate, and gave a 0.9 U meal dose | Nothing yet. `APSManager` now makes the profile again when the refresh sets the target. Review check: anything the activity refresh writes that the profile reads is read after the refresh |
| Flake, 1 January 2027: `BoostReadLimitTests` "Work that never answers gives the fallback at the limit" took 3.6 s against its 2 s bound once in a full hosted run (1,553 tests) while a review agent and the package tests shared the machine. It passed three times alone on the same tree, and in both full hosted runs on the commit before (30 December 2026); the change under test does not touch `answer(within:else:_:)` | Nothing yet. The 2 s bound measures the test host's scheduling as well as the 0.1 s limit; rerun alone before reading a failure of it as a fault |

A new incident adds a row here naming its check, or "nothing yet".
