# Boost-in-Trio

A faithful functional port of the AndroidAPS **"Boost"** algorithm into [Trio](https://github.com/nightscout/Trio) (iOS). It runs as an optional, mode-gated second pass over Trio's existing oref determination — so stock Trio behaviour is preserved unless you explicitly turn Boost **Active**.

> **Branches** (tim2000s/Trio, from 18 November 2026): `main` and `dev` follow nightscout's; `dev` also carries Adaptive Smoothing (PR #1302's branch `adaptive-smoothing`). `boost-in-trio` is `dev` plus Boost, and every Boost change lands there; nightscout `dev` is merged into `dev` and then `dev` into `boost-in-trio`. Earlier branches are kept as `archive/<name>` tags.
> **Source of truth:** the AndroidAPS branch `Boost-V6-mealtime-alpha` (a V5‑dosing build) — the port is verified line‑by‑line against it, not against upstream AndroidAPS.

---

## ⚠️ Safety / disclaimer

This is **experimental, do‑it‑yourself, open‑source software for an automated insulin‑delivery system**. It is **not** a medical device, is **not** approved by any regulator, and carries **no warranty**. It is not affiliated with or endorsed by the Trio or Nightscout projects.

Automated insulin dosing can cause serious harm, including severe hypoglycaemia. **You are solely responsible** for any device you build and run. Do not use this unless you fully understand the algorithm, can read the code, and accept the risk. Start in **Shadow** mode and review the logs before considering **Active**.

---

## What Boost is

Boost is an SMB‑centric dosing layer originally built for AndroidAPS. The port brings three pieces of that algorithm into Trio:

- **ISF** — Boost uses the ISF Trio presents: the profile ISF with the override, divided by autosens, Trio's own Dynamic ISF ratio (logarithmic or sigmoid) or a temp target's ratio, as stock oref works it out, and scaled by Boost's activity profile % as an AAPS percentage profile switch scales the profile. Boost's own TDD-based dynamic ISF, its `future_sens` weighting and the circadian ISF curve were removed on 8 December 2026 (entry below).
- V1 tier engine: AAPS's `DetermineBasalBoost.determine_basal` (ported October 2026 as `BoostV1Engine`): oref1 with Trio's ISF (given to the engine with BG impact 0, so its per‑BG prediction ISF and `future_sens` return that ISF unchanged), a target raised when the hypo prediction is low, a 30% maxDelta SMB limit, a 40‑minute low‑glucose suspend test, and eight SMB tiers (carb handling, UAM Boost, UAM High Boost, percent scale, acceleration, enhanced and regular oref1) with the G3 pre‑UAM hold, fast‑carb and post‑rescue scaling, the ML risk scale and tier downgrade, the cumulative 60‑minute cap and a 5× basal high temp while a tier is driving. In Boost active mode it is the determination. V6 replaces its SMB on the cycles V6 runs; its dose bounds V6 in the non‑meal states and the post‑rescue window, and it is what is delivered whenever V6 stands aside (asleep, Boost inactive, night window).
- **V5 meal engine** — a meal‑hypothesis **state machine** (IDLE → OBSERVING → CONFIRMED → COMMITTED → RECOVERING) driven by a continuous meal‑likelihood **signal score**, an **aggression budget**, per‑state **action multipliers**, and an ordered **Phase‑3 safety‑gate** stack. Two LightGBM models (hypo‑risk + meal‑likelihood) feed the score and damping.
- **V6 + environment** — anticipatory pre‑meal target, learned night window / sleep detection, and the activity/HR plumbing that shapes the inputs.

When Active, V5's computed SMB **overrides** the stock determination's SMB on cycles where a microbolus is allowed — exactly as the AndroidAPS build does.

## Modes (the safety gate)

Set under **Settings → Features → Boost (V6)**:

| Mode | Behaviour |
|------|-----------|
| **Off** | Stock Trio only. The entire Boost pass is skipped. |
| **Shadow (log only)** | Runs the full Boost engine and appends *what it would do* to the determination reason. **Does not change dosing** — output is byte‑identical to stock Trio. |
| **Active (doses)** | The V1 tier engine is the determination and V5 drives the SMB on the cycles it runs. |

**Shadow‑safety contract:** with mode `Off` or `Shadow`, the dosing output (units, rate, insulinReq, forecasts) is **byte‑identical to stock Trio** — every dosing‑affecting change is gated on `== .active`. This is verified by audit and is the foundation for evaluating Boost safely before enabling it.

## Architecture

```
BoostPort/BoostV5Core/            ← pure SwiftPM package (no Trio/HealthKit deps), unit-tested
  DynIsf                          ← AAPS DynISF maths, kept with its replay tests; Trio uses only deltaAccl
  BoostV1Engine                   ← V1 tier engine (DetermineBasalBoost), parity-checked against AAPS
  BoostV5Engine, MealHypothesis,  ← V5 state machine + score + budget + gates
  MealSignalScore, AggressionBudget, SafetyGates
  BoostTreeModel, BoostMlFeatureBuilder  ← LightGBM inference + v12 feature/ring-buffer builder
  SleepStateDetector, SleepHistoryTracker, NightMode, ActivityClassifier
  …

Trio/Sources/APS/OpenAPSSwift/Boost/   ← Trio-side glue
  BoostV1Determination            ← builds the V1 engine's inputs as OpenAPSBoostPlugin does; Boost-active determination
  BoostV5Adapter                  ← assembles V5 inputs, runs the engine, ML features, night mode
  BoostMLModels                   ← loads the bundled models + ring-buffer persistence
  BoostActivityStore / BoostMealTimeStore   ← UserDefaults-backed snapshots/history

Trio/Sources/Services/HealthKit/BoostActivityMonitor.swift  ← steps + HR → sleep/activity state
```

`BoostV5Core` is a pure package compiled **into** the Trio target (deterministic, unit‑testable in isolation). The glue layer adapts Trio's models and HealthKit to the core, and the second pass lives in `OpenAPSSwift.determineBasal`.

## Enabling it

1. **Settings → Features → Boost (V6)** → pick **Shadow** first.
2. Review the determination `reason` (and Nightscout devicestatus) — Boost logs its hypothesis state, score, and would‑be SMB each cycle.
3. Tune the V6 knobs if needed (see below).
4. Only switch to **Active** once you understand the shadow behaviour and accept the risk.

For sleep/night features to work, grant **Health** read access (steps + heart rate) when prompted; until then they are silently inert.

## Steps and heart rate

Boost uses steps to decide whether you are active or sitting still, and heart rate to check that decision when HR integration is on (Boost Exercise — Heart Rate). Apple Health cannot be read while the iPhone is locked, so from 3 December 2026 (commit `d4759a31a`) Boost also reads three sources that work on a locked phone, and takes the largest step count of all the sources it can read:

| Source | What you need | Where to turn it on |
|---|---|---|
| iPhone motion sensor | Motion & Fitness access for Trio | Allow it when Trio asks; nothing else to set |
| Apple Watch | The Trio watch app, which is part of the Trio build; no separate app. It installs on a paired watch with Trio while the Watch app's automatic install is on (the iOS default), otherwise from the Watch app's list of available apps | Settings → Devices → Smart Watch → Apple Watch → Heart Rate and Steps from Watch (off by default) |
| Garmin | The Boost watch face (`tim2000s/BoostGarmin`, branch `trio`, built with `monkey-trio.jungle`), sideloaded to the watch | Settings → Devices → Smart Watch → Garmin: Add Device, then Configure Device Apps → Watchface Selection: Boost |

What the step counts do, at the default settings (Boost Exercise — Steps):

- Active: more than 420 steps in 5 minutes, 800 in 15, 1,200 in 30 or 1,800 in 60. Insulin is lowered to the activity profile (80%) and meal detection is held back while you move.
- Inactive: fewer than 500 steps in 60 minutes, in the daytime, awake and outside a lie-in, with the Boost gate open (Boost in Active mode). Insulin is raised to the inactivity profile (130%). With HR integration on, the raise also needs a usable heart rate in zone 1.
- Steps that cannot be read on any source leave the profile at 100% (`stepsUnknown`).

How each source behaves:

- iPhone: counts while the phone is with you. A phone left on a desk while you walk reads 0 steps and can allow the inactivity raise, as AAPS's phone step counter does.
- Apple Watch: steps from the watch's motion sensor, heart rate from the watch's own health data. With a G7 and "Read on Apple Watch" on, the sensor wakes the watch app about every 5 minutes and it sends each time; without that it sends a few times an hour. Boost ignores watch steps more than 10 minutes old. Watch steps always count towards Active, but they make the steps readable for the inactivity raise only while the watch is worn and counting with its motion sensor. Watch heart rate is used when Apple Health has none. Not yet tested on a real watch: the developer has no Apple Watch, and logs from anyone who tries it are wanted.
- Garmin: the face sends heart rate and its daily step counter every 5 minutes. Its heart rate is used straight away when neither Apple Health nor an Apple Watch has one. Steps are used only after the face has sent for an unbroken hour, so a walk out of Bluetooth range is not read as sitting still. Wear one Garmin: on 4 December 2026, with two worn, a Garmin Connect sync raised the face's counter by about 5,900 steps at once, and the jump read as an hour of activity.

Where to see it: tap the loop circle at the top of the Home screen. The Heart Rate and Steps section shows the latest heart rate, the steps in the last 30 and 60 minutes, the activity state and its effect on insulin. The Boost section above it says what Boost decided and names the setting that decided it. With Boost in Active mode, the lock-screen Live Activity shows Boost's meal phase and dose in a few words.

Turning a source off: switch it off where it was turned on. The way back for the whole change is setting `BoostActivityMonitor.extraStepFeedsDose` to false, which keeps the sources visible in the log (`feeds=shadow`) but out of dosing.

### Building and loading the Garmin face

The face is a Connect IQ watch face in `tim2000s/BoostGarmin`, branch `trio`. That repository has two builds from the same source; the Trio one is `monkey-trio.jungle`, which takes Trio's Connect IQ push and sends heart rate and steps back. Which one is built is fixed at build time, so the face needs no setting on the phone. It has been built with Connect IQ SDK 9.2.0 for the Venu 2 and Venu 3; the other watches in its `manifest.xml` have not been built.

One-time setup on the Mac:

1. Install the Connect IQ SDK Manager (needs a Garmin developer account), then use it to download an SDK and the device files for your watch.
2. `monkeyc` needs Java. The runtime inside Android Studio works: `export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"` and put `$JAVA_HOME/bin` on `PATH`.
3. A developer key signs the build. Make one in the BoostGarmin checkout (its `.gitignore` already covers it) with `openssl genrsa -out developer_key.pem 4096`, then `openssl pkcs8 -topk8 -inform PEM -outform DER -in developer_key.pem -out developer_key -nocrypt`, and keep a backup: a face can only be updated with the key that signed it.

Build, from the BoostGarmin checkout on branch `trio`, with `-d` set to your watch's product id from `manifest.xml`:

```
SDK="$HOME/Library/Application Support/Garmin/ConnectIQ/Sdks/connectiq-sdk-mac-9.2.0-2026-06-09-92a1605b2"
"$SDK/bin/monkeyc" -d venu3 -f monkey-trio.jungle -o build-trio/boost-trio-venu3.prg -y developer_key -l 2
```

The build should end with `BUILD SUCCESSFUL`. A `.prg` is built for one watch model. To try it in the simulator first, run `"$SDK/bin/connectiq"`, then `"$SDK/bin/monkeydo" build-trio/boost-trio-venu3.prg venu3`.

Loading it:

1. Connect the watch to the Mac by USB. Older watches mount as a drive. Newer ones, the Venu 2 and 3 among them, use MTP and do not appear in Finder, so use an MTP client such as OpenMTP.
2. Copy the `.prg` into `GARMIN/APPS/` on the watch, disconnect, and choose the face from the watch face list.
3. The iPhone needs Garmin Connect installed with the watch paired in it. Then in Trio: Settings → Devices → Smart Watch → Garmin → Add Device, pick the watch, and set Configure Device Apps → Watchface Selection to Boost.

Trio finds the face by its app id, `c87388c1-f2c7-4b3b-aec0-ed1d11af74de` in `GarminWatchSettings.swift`, which `manifest.xml` holds without hyphens as `c87388c1f2c74b3baec0ed1d11af74de`. That `id` must stay as it is. To remove the face, delete the `.prg` from `GARMIN/APPS/` and set Watchface Selection in Trio back to the face you use.

## Settings

Under **Settings → Features**, the Boost sections are:

- **Boost (V6)** — mode (Off / Shadow / Active).
- **Boost V6 Tuning** — Aggression, Hypo Caution, Sensitivity, Confirmed/Committed dose caps, fast‑carb confirm.
- **High temp target above** (in Night Mode timing and gating) — a temp target above it switches Boost off, and so does an override's target when no temp target is set (from 13 December 2026, by the owner's decision; AAPS has no override target, so this is a Trio addition); formerly the Boost Dynamic ISF normal target, whose other settings were removed on 8 December 2026.
- **Boost Night Mode** — overnight SMB suppression: window, BG offset, disable‑with‑COB / low‑TT, auto‑by‑sleep.
- **Boost V6 Pre‑Meal** — anticipatory lower‑only target before learned meal times.
- **Boost Exercise — Steps / Heart Rate / Post‑Exercise** — activity classification inputs (see *Deferred* below).

Glucose‑valued settings respect your mmol/L vs mg/dL display unit.

Each setting shows its description under its title, as AAPS Boost does. The texts are the AAPS
Boost 6.3.2 preference summaries, with Health Connect and Wear OS replaced by Apple Health and night
times given in hours. The primer has one switch, Force primer as bolus, as in AAPS; the temp-basal
route behind it is auto-config's and no longer appears on the screen. The re-evaluation still treats a
temp-basal route it did not record writing as the person's, which now covers only values set before
the switch was removed.

## Auto‑configuration (first activation)

The first time Boost is switched to **Active**, it **seeds the V6 knobs from your own recent dosing
history** (last 14 days) instead of dropping you onto generic defaults — the same principle, and the
**same pure calculator**, as the AndroidAPS build (`BoostV5AutoConfig`, in `BoostV5Core`, shared by
both platforms and verified in numeric parity). Because it reads only dosing history + glycaemia, it
works from **standard oref** — you don't need to have come from a Boost install.

**How it behaves (the guard‑rails):**
- Runs in the background on Active cycles, with **per‑knob resolution** (`boostV5AutoConfigResolved`, mirrors AAPS b2c0705e5e): each knob is attempted until it has either been **applied once** or been **skipped because you tuned it** — both mark it resolved and it is never revisited. Knobs added to auto‑config in a later update still get derived on existing installs. The legacy global one‑shot flag (`boostV5AutoConfigDone`) migrates on first run: knobs you moved off factory default stay untouched forever; knobs still at stock become derivable again.
- **Suggestion‑only.** Aggression / Hypo‑Caution / fast‑carb only ever move in the *protective* direction, and seed only while still **at a factory default** — *any* factory default that setting ever shipped with (the cap defaults changed on 2026‑06‑26, so a value carried over from an older build still counts as untouched; a value merely *persisted at* a default — e.g. a settings import — never blocks a suggestion). The two **dosing caps** and the cumulative cap are additionally gated on an explicit **per‑knob “user‑touched” flag** — set only when you move that cap's slider (`onEditingChanged`, never programmatically) — so auto‑config can seed a cap (and raise it for a genuine new user) but **never overrides a cap you set yourself**, even one you set to the default value.
- Needs **≥ 7 days of data and ≥ 1500 CGM readings**, or it does nothing and **retries on a later cycle**.
- **Never raises aggression** above neutral on day one; safety knobs only ever *tighten*.
- **Wrapped so any failure is logged and swallowed** — it can never block or alter the dose path.

**How it determines each setting (the exact rules — identical to AndroidAPS):** it gathers, over the
last 14 days, your **true TDD** (from `TDDStorage.calculateTDD`, with a **5–200 U/day sanity guard** and
a conservative **bolus‑only fallback** if pump TDD is unavailable/implausible), your **meal‑bolus and SMB
sizes** (split from pump history), your **time‑below‑range** (% < 70 and % < 54 mg/dL), and your existing
**max‑IOB / max‑bolus**. Then:

| Setting (range) | Rule |
|---|---|
| **HypoCaution** (1.0–2.0) | `clamp(1.0 + max(0, TBR<70% − 4)/4 + max(0, TBR<54% − 1)×0.5, 1.0, 2.0)` |
| **Aggression** (0.7–1.6) | `0.85` if hypo‑prone (TBR<54% > 1.5 **or** TBR<70% > 6%); `0.92` if TBR<70% > 4%; else **1.0**. Never above 1.0. |
| **Confirmed cap** (0–7.5 U) | `clamp(max(p90 meal boluses, p95 SMBs), 1.5, 7.5)` — the meal‑bolus p90 only participates with **≥ 10 manual boluses** in the window (a percentile of a handful of boluses is noise, not a habit); below that the cap comes from the SMB p95 alone. |
| **Committed cap** (0–5.0 U) | `clamp(max(p75 SMBs, TDD/40), 0.25, 5.0)` — whichever of the two terms is larger, so above 2.5 U only for a median TDD above 100 U or an SMB 75th percentile above 2.5 U. Re-derivation scales the current cap, including one set by hand, with the derivation, at most 25% a run and never above 5.0 U. |
| **Cumulative SMB cap / 60 min** | `clamp(Confirmed + 2×Committed, 1.0, 10.0)` — one confirm shot plus two holds per hour, clamped only to the preference range. Computed from the **final operative** per‑shot caps (kept‑or‑derived), so a kept user value sizes the hourly budget, not a derivation that never applied. Written to `boostCumulativeSmbCap60Min`; the active override enforces it as the rolling‑60‑min anti‑stacking cap. |
| **Bolus cap** | carried from your pump's max bolus (clamped). Boost max IOB is not auto-configured: at its 12 U default Boost uses your max IOB. |
| **Fast‑carb confirm** | **off** if hypo‑prone, otherwise on. |

**TBR raise‑guard:** a dose‑cap **raise** (Confirmed / Committed / Cumulative going *up* from the
current value) is **not auto‑applied when 14‑day time‑below‑70 exceeds 4%** — it is surfaced as a
suggestion in the notification instead (set it manually if desired). Lowerings and all non‑cap
tightenings always apply.

Run now, and the override (November 2026, Trio and AAPS). Advanced Boost has a "Run auto-config now"
action. It runs the weekly re-derivation immediately (28-day window, which restarts the 7-day clock)
with Boost Active, once first set-up has resolved every knob and at least 24 hours after the last run
of either kind, and lists what each setting did. The 24 hours is there because each run moves a cap
at most a quarter of the way and some changes wait for two runs to agree, so repeated presses would
otherwise step a cap up within minutes. Its dialog has an
"Override hypo protections" switch, off each time the dialog opens. With it on, that one run does not
apply the raise guard (time below 70 mg/dL over 4.0%, or below 54 mg/dL at 1.0% or more) to the dose
caps, aggression, hypo caution, the cumulative cap, the primer, or the two insulin-adding switches. The
deadband, the confirmation filter and every value's own bounds still apply. Scheduled runs never take
the override. A run where the override lifts a guard keeps its votes (values waiting to repeat, and
the two switches' verdicts) in a ledger of their own, and any other run clears that ledger, so an
overridden vote is confirmed only by the very next run being overridden too. This can add insulin, and only when the person chooses it.

A well‑controlled user lands on a fully neutral config (Aggression 1.0, HypoCaution 1.0, fast‑carb on);
a low‑prone user gets gentler aggression, more hypo damping, tighter caps, and fast‑carb off — all in the
conservative direction.

**Testing.** The derivation was validated against **12 real users from a research database** (an
OpenAPS/Trio cohort and an AndroidAPS cohort, 400–720 days each): each user's real history produced their
knobs, which were then run through the Boost engine over the user's own logged cycles and probed for
danger — **no dangerous dosing** (dose‑into‑low ≤ 0.2% of cycles, blocked by the hard *minGuardBG ≥ 80*
gate; protective knobs *reduced* lows 15–24% for hypo‑prone users; never more aggressive than the
engine's default). The calculator itself ships unit tests in `BoostV5Core` (clamps, percentile
interpolation, hypo‑prone vs neutral, big‑meal cap coverage, the cumulative‑cap invariant), and a
2026‑06‑26 adversarial review specifically hardened the cap‑seeding (the user‑touched flag above) and the
active‑override safety envelope. See the AndroidAPS `BOOST.md` §3 for the full write‑up.

## Overnight behaviour

This mirrors the running AndroidAPS build:

1. A **drought‑based sleep detector** (HR + steps + clock, with HR‑drought and transmission‑resume handling) decides SLEEPING — robust to the sparse overnight HR HealthKit typically provides. Since 2026‑10‑08 (AAPS `5a1c852a57`) a transmission‑resume burst in the core night wakes the detector only with at least 20 steps (15‑min bucket or 60‑min cumulative growth), because watches that upload HR in batches produce such a burst every 15 to 30 minutes with nobody awake. Within 90 minutes of the scheduled wake the burst alone still wakes.
2. While asleep, **V6 stops overriding the SMB** and the de‑aggressed base dose stands.
3. The Boost gate closes inside the configured night window whatever the night‑mode toggle says, and whenever the detector reads SLEEPING (AAPS `47a815aedf`). The detector can close the gate but cannot reopen it inside the window, and carbs on board do not reopen it. With the gate closed there is no V6 dosing and the base oref SMB stands. Before this change a user with night mode off had the gate open all night. For one hysteresis period plus one cycle (15 minutes) after the detector leaves SLEEPING by its clock boundary, the gate and the inactivity exclusion still treat the user as asleep (AAPS `a33752c9aa` #18).
4. **Night mode** suppresses SMB on top of that within the night window.
5. A **SleepHistoryTracker** learns your habitual night window and resting HR over ~28 days (≥7 sessions) and feeds them to the detector; below that threshold it uses the configured values.
6. The V6 pre‑meal target applies only outside the configured night window, with the detector neither SLEEPING nor PRE_SLEEP, with no temp target and outside the post‑rescue window; a suppressed target is logged as `V6 pre-meal SUPPRESSED (<why>)`. The meal‑time learner records a session only when it starts outside the window with the detector AWAKE, and learned sessions that fall inside the window are dropped from the stored history (AAPS `a33752c9aa` #8).

The activity classifier runs whatever the gate says, so exercise inside the night window keeps its reduced profile and raised target. Only the inactivity raise, which adds insulin, needs the gate open (AAPS `a33752c9aa` #11). With heart‑rate integration on, the raise also needs heart rate in zone 1: zone 2 and above (easy cycling or rowing with almost no steps) withholds it as HR_ELEVATED (AAPS `477e649338`), and no usable heart rate, whether none in the window or a frozen value, withholds it as HR_UNAVAILABLE (AAPS `a33752c9aa` #12). Neither changes the target or starts exercise handling.

The sleep detector is advanced on the loop cadence (not only on HealthKit callbacks) so it cannot go stale overnight.

## Faithfulness, and what is intentionally different

**Verified faithful to `Boost-V6-mealtime-alpha`:** the V5 engine (every state‑machine threshold, signal‑score weight, aggression budget, and safety gate), the DynISF/`future_sens` maths, the **v12 hypo‑risk model** (53‑feature vector + 6‑cycle lag ring buffer; model JSON byte‑identical) and the 8‑feature meal model, the drought sleep detector, SleepHistoryTracker, and night mode.

**Intentionally different / deferred:**
- **Activity‑load (festival) telemetry** — ported but **not wired** (shadow‑only logging; zero dosing effect). Deferred.
- **Exercise / post‑exercise** modifiers — **now wired live** (2026‑07, AAPS `2a9d096d8b`): `exerciseActive` / `inPostExerciseWindow` from the activity classifier feed the V6 meal‑score exercise damping, the fast‑confirm `!exercising` gate, and the AggressionBudget post‑exercise damper. (STRESS is never classified in Trio, matching AAPS dead‑code parity.)
- **Composed Phase‑3 brake floor** (2026‑07, AAPS `e0f18ddd0e` + `730b3dcb2c`) — ported as the **default‑OFF** "Phase‑3 composed brake floor" Advanced toggle. When ON (and V6 is the active doser), floors the delivered dose at F=0.25 of the hypo‑damped budget on meal‑session high cycles, so the multiplicative brake stack (median 0.037) can't round a mid‑meal dose to zero. The per‑user TBR gate is now **ENFORCED in code** (2026‑07‑08, AAPS `9110ef2520` + `8b492a08e7`): the floor engages only while trailing‑14d **TBR<63 < 2.0% AND TBR<70 < 3.5%**, fail‑closed (a hypo‑prone user can't get the insulin‑adding floor even if toggled on). Trio computes those from an hourly‑throttled 14d BG scan in `APSManager` (fed to `BoostComposedFloorGate`) and ANDs it into `composedFloorActive`. Toggle OFF is bit‑identical to before.
- **Degraded‑HR sleep fallback + steps‑alone wake** (2026‑07‑08, AAPS `dea9d300ff`) — the sleep detector now treats an *intermittent* HR feed (< 3 fresh samples/15 min, not just fully dead) as unreliable so a degraded overnight feed still reaches SLEEPING on the clock (entry reason "time"); stray samples no longer reset the drought clock. Wake adds a **steps‑alone rule** (≥ 250 cumulative steps, reason "steps") that fires only when HR is unreliable, while the gentle HR+steps rule is time‑gated to ±90 min of scheduled wake. Fixes the 3‑night stuck‑in‑PRE_SLEEP failure. Wake‑learner trains on "steps" too.
- **V6 meal state and dose seam, October 2026** (AAPS `82f47416c5`, `c237a4d081`, `6ab6cf9e3d`, `a33752c9aa` items 1 and 10). An announced meal (carbs on board, or a manual, wizard or external bolus within 120 minutes) confirms into COMMITTED rather than the 1.8x CONFIRMED shot, and receives no OBSERVING primer. One confirm per meal: the session lock survives the RECOVERING to IDLE exit and any reset, and is released 90 minutes after the last CONFIRMED or COMMITTED cycle or after 30 minutes of unbroken non‑positive deltas; inside it a rise re‑engages COMMITTED through the slow path only. A meal state whose clock anchor is more than 30 minutes old is reset, OBSERVING peaks expire after 30 minutes, and the sustained‑score early confirm needs a four‑minute run rather than two invocations. The primer is sized after Phase 3, never fires when a hard gate did, is scaled by the mlHypoRisk damper, and in bolus mode only the primer itself escapes the V1 bound. The confirm‑tranche release is dropped outside COMMITTED, on a hard gate, in the post‑rescue window and on any cycle where the override did not run, and is clamped to the maxIOB and CONFIRMED‑cap headroom; the primer temp‑basal route reads the running temp when the base engine returns no rate. The meal‑state reset triggers are wired from what Trio holds: the pump's suspend state from pump history, and a change in the insulin‑scaling override, which is the analogue of an AAPS percentage profile switch. Three differences from AAPS, each a modelling choice: `loopSuspended` stays false, since Trio has no timed loop suspension and a loop that stops running is caught by the staleness reset; an edit to the stored profile schedule is not detected as a switch, because schedule values change at every block boundary; and, since the V1 port, the tranche ceiling is min(Boost max IOB, max IOB) as in AAPS. AAPS `a33752c9aa` item 9 (V1's tier SMB capped at base oref when V6 returns no decision) is N/A: it guards V6 throwing, and Trio's V6 engine is a non‑throwing pure function, so the case cannot arise.
- V1 tier engine, October 2026. `BoostV1Engine` is a line‑for‑line port of `DetermineBasalBoost.determine_basal` at AAPS `origin/dev` `579fc0cd19`. Its parity was checked against the real Kotlin engine on 60,000 generated cycles (tim2000s/trio-boost-v1-parity), every RT field to 1e‑9 and every prediction series exactly, with no mismatch; every tier was reached at least 359 times. The inputs are built as `OpenAPSBoostPlugin` builds them: the override‑adjusted profile ISF scaled by the activity profile %, `variable_sens` and `sensNormalTarget` from the Boost ISF, the profile targets with an override target and the V6 pre‑meal target, the oref autosens ratio where it applies, the 60‑ and 45‑minute glucose lows, the SMB volume and age from pump history, the post‑exercise recovery scale on the bolus cap and the boost scale, and the Boost gate. The V1 settings (bolus cap, insulinReq %, boost scale, percent scale and its switch) are not shown in the settings screens. Boost with a high temp target has been on the Boost V6 Tuning section, after Boost max IOB as on the AAPS V6 screen, since 10 December 2026; auto‑config carries the user's max bolus into the bolus cap, as AAPS does, and the rest keep AAPS's defaults. The port also hid Boost max IOB, on the belief that AAPS's V6 screen does not show it; it does (as an essential), and the hidden 1 U default stopped daytime SMBs (the Boost max IOB entry below). The ML models run inside V1 with its own insulinReq and target, and V6 reads their scores from it, as AAPS's V6 reads `rT.mlHypoRisk`. The composed post‑rescue rebound guard and its tight‑ramp trial arm moved from the V6 seam into V1, where AAPS applies them. Two Trio levers remain: the master SMB switch and the scheduled SMB‑off window remove the engine's microbolus permission. Not ported with it: the activity classifier's target change (`targetBgMgdl`) still does not reach the targets, as before the port, and the flat‑CGM flag is always false (Libre 1 only in AAPS).
- Boost 6.3.0 on AAPS 4.0.0, November 2026. Synced to tag `4.0.0-boost-6.3.0` (granular history on `boost-public-candidate-4.0.0` in the 4.0 checkout); the next re-sync starts there. Ported, all gated on Boost active: COMMITTED held until the rise is below 3 mg/dL per 5 min, and RECOVERING re-entering COMMITTED above 8; the primer opened by a sustained rise (short average at least 3) instead of acceleration, and withheld once the session has committed; RECOVERING capped at the committed cap; the budget floor divided by Hypo Caution above 1.0; the V6 rapid-rise check on the largest of the latest change and the two averages; aggressive early confirm also held by the 14-day TBR gate; V1's accelerating-rise threshold needing a rise and never going below the LGS setting; V1's low zero temps tagged `lowSuspend=1; ` and the V6 override skipped on such a cycle; the 15 and 20 minute ceilings on the SMB basal minutes (replaced in 6.3.2, next entry); percent scale on by default for new installs, a stored value kept; re-derivation holding every insulin-adding move under the TBR guard, never raising aggression above 1.0, keeping a cumulative cap or primer the user set (a written ledger in `BoostRedriveStore`) and holding a larger primer under the guard; the weekly re-evaluation of the primer route and of the two insulin-adding switches; the sleep pre-window hold with its two wake routes and steps alone ending sleep in the 90 minutes before night end; the lie-in starting at the learned night end and ended by a genuine wake (until the lie-in hold was ported, entry below, only a wake in the 90 minutes before night end could count in Trio); learned sleep times converted at each session's own UTC offset. Not yet ported: the per-person tranche threshold derived from 45 days of confirm episodes (it needs the V6 state history, which Trio keeps only in determination reasons), the insulin-need watch (a notification, no dosing), the hourly retry limit on unfinished onboarding, wake step growth measured on watch and phone separately (Trio takes the largest per-source HealthKit day total), and the two smoother changes (a backwards step of up to 5 minutes no longer resetting learning, and the persistent bucketing anchor), which wait for the three-way rolling replay this repository requires. Shadow-only additions (the V13 hypo model, the four-column hypo shadow, the VWA-TDD shadow and the two bedtime estimates), the device-age telemetry and the Health Connect, Wear and step-sensor mechanics are N/A. One difference remains: the percent-scale default reaches no existing install, because Trio stores the whole preferences struct, so every install already holds the old `false` and has no setting to change it.
- Boost max IOB defaults to 12 U and uses max IOB below that, 17 November 2026, agreed for both apps (AAPS's change is made separately in its own repository). Boost max IOB is shown on the Boost screen, beside Aggression and Hypo Caution, from 0.1 to 12 U. Boost uses min(Boost max IOB, max IOB), read from the profile on every cycle, and passes that reduced value to V1 as AAPS passes `boost_maxIOB`. At the default of 12 U, the setting's maximum, Boost therefore uses max IOB, follows a change to it, stops at 12 U (as AAPS does) and is 0 in a dosing mode that sets max IOB to 0. A lower value is the person's own limit. The value feeds the V1 tier guards (`iob < boostMaxIOB`), their clamps and the spike override, and V6's ceiling, its headroom brake, the primer's headroom factor (1 − IOB/ceiling) and the confirm-tranche ceiling. Auto-config no longer writes it, in onboarding or the weekly re-derivation, since a written copy would read as the person's value and stop following. The default is the maximum rather than a 0 meaning "follow" so that the way back is safe: an older build reads the stored value raw, and its decode clamp would turn 0 into 0.1 U, where 12 stays bounded by max IOB. Why: the port kept the setting hidden at AAPS's 1.0 U default until onboarding copied max IOB into it, which needs seven days of Trio's own history and never happened on a one-minute CGM (fixed separately). In a non-meal state the seam delivers min(V6, V1), and V6 was clamped to 1.0 U minus IOB, so from 1 U on board every daytime cycle with the Boost gate open delivered 0 U; between 0.5 and 1 U the brake scaled it to 85, 60 or 40%. Migration differs from AAPS: no Trio user could have chosen a value, so every stored value from before this change (the factory 1.0, an onboarding copy, or an imported value) is set to 12 once, marked by `boostMaxIOBMigrated` in the stored preferences. AAPS, which has had the setting on screen, resets only its factory 1.0 and auto-config's copies. Direction: adds insulin wherever the old ceiling was below the current max IOB. Max IOB, the per-shot caps and the rolling 60-minute SMB cap still bound every dose, and V1's own max IOB clamps bound a set value above a later-lowered max IOB. Evidence for keeping a separate limit rather than using max IOB outright (boost-experiments `3759ff4` to `f0d0fc1`, AAPS logs): with the cap lifted, 13.7% (12.2 to 15.1) of capped runs would have gone below 70 even after a zero temp (a figure that still includes one person's runs held at 1.0 U by the AAPS Simple Mode bug), while Boost's excess lows against oref are at low IOB (below 30% of max IOB) and not shown near the ceiling, where the intervals are wide. No factor below 100% is used, because no IOB fraction marks where Boost's lows rise.
- Boost 6.3.2 on AAPS 4.0.0, 8 November 2026. Synced to tag `4.0.0-boost-6.3.2`; 6.3.1 changed only AAPS preference handling of the night mode offset, which Trio stores in mg/dL without unit detection, so it had nothing to port. Ported: the SMB basal minutes become starting values. The 6.3.0 clamp to 15 and 20 minutes is removed, and the first cycle with Boost active lowers each of the two settings that is above 15 (standard) or 20 (UAM) to that value, once, with an alert; afterwards either setting is the person's to change, including above the starting values. This differs from AAPS, which writes a seed only where nothing is stored. Trio stores the whole preferences struct, so nothing is ever unstored, and Trio's 6.3.0 clamp acted at read time where the AAPS ceiling rewrote the settings, so an AAPS install reaches 6.3.2 at or below the seeds and a Trio install does not. Lowering once reproduces the AAPS state and doses no more than the clamp did; its cost is that a value above the seeds set by hand before Boost was first active is lowered once. Review before pushing found two more: re-derivation now waits until onboarding has resolved every knob, as AAPS does, so a switch it writes is not later taken by onboarding as set by the person; and the weekly primer-route re-evaluation moves a temp-basal route back to the bolus only where auto-config recorded writing the temp basal, because Trio, unlike AAPS, has a settings toggle for the route, so an unrecorded value may be the person's. A once-only flag (`boost.smbBasalMinutesSeeded` in UserDefaults) stands in for AAPS's stored-key check. Two cases add insulin against `111c3f47a`, both matching AAPS 6.3.2 where a value is the person's: a setting raised by hand after the first active cycle, and an override preset with its own SMB minutes, which the clamp held and which now reaches V1 as set. Shadow mode sizes its would-be dose at the unseeded values until Boost is first active, and the seeded values stay when Boost is switched off. The V6 pre-meal target being shown in the profile's units needed no change, since Trio's slider already converts it. N/A, as AAPS framework: the reset of SMB minutes on import from AAPS without Boost, the Boost overview as start screen with its stale-result marker and tab-row setting, and the blank watch complications out of contact.
- The morning lie-in held in the sleep detector, 12 November 2026 (AAPS `3111f79ee2`, committed in July as V7-shadow only and so skipped by the port, and live in 6.3.2, which passes the sleep-in hours and steps to the detector). SLEEPING is now held from night end (the learned one where later) for the sleep-in hours, and the hard boundary exit moves to the end of that window. Inside it three routes end sleep: 60-min step growth at the sleep-in steps setting with no HR needed, the HR plus steps wake (until now trusted only in the 90 minutes before night end), and an HR burst after a drought without steps. All three train the wake learner. The two step routes also stand the lie-in failsafe down for the rest of the morning; the burst does not, so after a burst alone Boost stays off until the 60-min steps reach the setting, as in AAPS. Every steps-alone route, including the pre-window one, now uses the sleep-in steps setting in place of the fixed 250 (equal at the default). Also ported, from the same unified threshold (AAPS `68ec1e2603`, July, part of the 6.2.0 squash and missed by the October port): PRE_SLEEP ends at once on 60-min step growth at that setting, so someone up early, outside the configured night window, is no longer held under night-mode SMB rules until the clock (inside the window the clock still holds them); it gives no wake reason, so the learner does not train on it. Direction: before this, Boost stayed off through the lie-in until 60-min steps reached the setting, whatever the detector saw; now an HR plus steps wake ends it sooner, which can add insulin earlier in the morning, matching AAPS. On a morning with no wake signal Boost stays off as before, now through the detector as well as the failsafe. A sleep-in long enough that the lie-in reaches back to the candidacy start (13.5 h or more with a 22:00 to 07:00 night, against an 18 h maximum) breaks the hold window, so sleep ends as boundary every cycle or two; AAPS behaves the same, and dosing stays held by the night window clock and the failsafe. Not ported: the wake HR sustain count scaled to the loop's cadence. This entry also listed AAPS clearing the step samples and HR streak on a hysteresis wake, as affecting only later wake evidence while AWAKE; the 6.3.3 replay showed it also decides whether a return to sleep within the hour ends again, and Trio follows AAPS from 18 November (6.3.3 entry). The Boost version, 6.3.2, is now a constant (`BoostVersion.synced`) shown under the Trio version in Settings and written in the startup log, since APP_VERSION is upstream Trio's.
- Boost 6.3.3 on AAPS 4.0.0, 18 November 2026. Synced to `boost-6.3.3-pr` at `9bb6404df2` in tim2000s/Boost (local to the AAPS session when ported; no tag yet). Ported: the committed cap's setting now runs from 0 to 5.0 U (`bb9ea37fc5`), and auto-config uses the same range (`9bb6404df2`, which replaced the 2.5 U auto ceiling of `bb9ea37fc5` the same day). The derivation is the larger of the 75th-percentile SMB and TDD/40, so it passes 2.5 U only for a median TDD above 100 U or an SMB 75th percentile above 2.5 U. The weekly re-derivation scales the cap with the derivation whoever set it, as it did below 2.5 U, at most 25% a run; Trio clamps it to 5.0 U explicitly, since its re-derivation has no per-setting range clamp (the Kotlin's coerceIn). The primer, a fraction of the committed cap, is now held to its own 2.5 U maximum, and onboarding and re-derivation size it from the policy fraction (`primerFrac`) rather than primer over cap, which stops being the fraction once the primer is held and would lower the primer while the cap rose. The default stays 0.5 U. Also ported: the sleep detector without a heart-rate feed (`ecaad5ec6b`). With no valid HR in HealthKit in the last 24 h, rechecked at most every 30 min, sleep candidacy and the pre-window hold start at night start rather than 90 min before it, PRE_SLEEP cannot start candidacy before night start, and the learned night start may move later but not earlier. Before this, someone without a watch qualified on the no-HR clock fallback as soon as candidacy opened, the hold kept it, and the evening meal ran as SLEEPING with V6 and the tiers off; the learned start then drifted towards those early onsets. A failed HealthKit query, which is what a locked phone returns, keeps the last answer, and the answer starts as "feed present", so a person with a feed is unchanged. Already in Trio from 17 November (entry above): Boost max IOB at 12 U following max IOB (`1a74a5600c`), with Trio's own one-time migration. N/A: the night insulin-need shadow (`dd5831280e`), since Trio has no insulin-need watch; and the light AAPS overview (`ddf28a0535`), which is AAPS interface. Direction: the committed cap change adds insulin for a person with a median TDD above 100 U or an SMB 75th percentile above 2.5 U, where auto-config can now set a per-cycle hold of up to 5.0 U nobody chose, and for a cap set above 2.5 U, which re-derivation can now raise; max bolus, max IOB and the 10 U 60-minute cap still bound every dose. Backtested on 18 November: over 502 trailing 14- and 28-day windows from 17 AAPS users, Trio's own auto-config gives the cap the AAPS study does on every window, and none passes 2.5 U (largest 1.60 U); Trio users are not in the data, so a median TDD above 100 U rests on the unit tests. The sleep change adds insulin for a person without an HR feed before night start, where Boost was off and is now on as in the daytime: over the whole 90 min, or with night mode's sleep detection on, only from 90 to 60 min before night start, since PRE_SLEEP closes the Boost gate for the last hour as in AAPS. One difference from AAPS: Trio counts any heart-rate sample in HealthKit as a feed, where AAPS hears heart rate only from a watch, so a scale or camera app that writes one reading a day keeps the early window; that is the behaviour before this change, never more insulin than it. Replayed against the Kotlin at `ecaad5ec6b` on the AAPS no-HR study's 26 user-periods (`SleepNoHrReplayParityTests`, harness in `trio-boost-v1-parity`), Trio matched on every cycle after one fix: a wake on step evidence now starts the step history and HR streak empty, as the Kotlin's does, so the steps that woke someone cannot end a return to sleep within the hour without new movement. Before the fix Trio was awake where AAPS slept on 331 of 550,467 cycle-scenarios and never the reverse, so the fix holds less insulin at night on those cycles.
- The step feed's availability, 20 November 2026 (AAPS `StepFeed`, in 6.2.0 as `36a81e3f0f` and missed by the October port). HealthKit cannot be read while the iPhone is locked, and the step queries failed to 0, so a locked phone read as a person sitting still. With HR integration off, the default, that was classified INACTIVE outside the night window and the profile went to 130%. A failed step read now makes the feed unavailable (`errorNoData`, HealthKit's answer for a window with no samples, is still 0 steps), and with the feed unavailable the INACTIVE branch does not run: the state is `stepsUnknown` and the profile stays at 100%, as AAPS's "steps-unknown". HR-only resistance and stress still run. One difference from AAPS: AAPS also stands the steps-based lie-in failsafe down when the feed is unavailable, and Trio does not. On Android a dark feed is a pedometer that has not reported since boot, which is rare; on an iPhone it is every morning the phone lies locked in bed, and standing the failsafe down then would let Boost dose through the lie-in whenever the detector reads awake. The failsafe only withholds Boost, so keeping it is the cautious side. Direction: removes insulin, the 30% raise, while the phone is locked during the day with HR integration off; with it on, missing HR already withheld the raise. Not replayed: the history has no record of when the phone was locked, so the unit tests carry it. Still open, as before this change: HealthKit hides a denied read, so a person who refused step access or has Motion & Fitness off gets `errorNoData`, reads as 0 steps with the feed available, and can still be classified INACTIVE all day with HR integration off (AAPS's liveness test would catch it; `freshStepSources` could). And locking the phone during exercise ends the exercise state, as a dark feed does in AAPS.
- The lie-in on unread steps, 27 November 2026. AAPS gates its separate lie-in failsafe on the step feed (`StepFeed.sleepInActive`), and Trio now does the same in both of its lie-in checks. Trio also stands down the sleep detector's own lie-in hold when the steps were not read this cycle, first as a Trio difference and, from AAPS `bb8c3305ea` (wip-6.4.0, 27 November 2026), as AAPS does, with a watch feed counting for the lie-in while its newest batch is within 30 minutes (`StepFeed.availableForLieIn`): with `stepsAvailable` false the detector runs with no lie-in window, so SLEEPING ends at night end as a boundary exit, which is not learned from. Why: on Android the step counter is almost always readable, so the hold rarely sees a dark feed; on an iPhone HealthKit fails every read while the phone is locked, and a hold that only steps can end then runs to night end plus the lie-in whatever the person is doing. User R, 27 November 2026, stayed SLEEPING to 09:00 after a 07:16 breakfast and bolus, with V6 held back throughout. Direction: adds insulin, since the Boost gate can open from night end on a locked phone. The night window, the detector before night end and the lie-in on any cycle that reads steps still hold. Tests: `SleepLieInStepFeedTests` (core), `BoostLieInStepFeedTests` (hosted).
- Boost 6.4.1 lie-in and late heart-rate batches, 6 December 2026 (AAPS `wip-6.4.1`, from `9ada6b7c14` to `dff86d7f11`; the reverted `ca5571b50d` is not ported), from an AAPS field log of the same day (Boost 6.4.0, Garmin Venu 3). Trio had the same three faults; it has no lie-in-hours-of-0 fault (`cc5e2ce040`), since both of its lie-in checks already return nothing at 0. The lie-in failsafe kept a wake only from the sleep detector, and a detector already falsely AWAKE records none, so once the walk that cleared the failsafe left the 60-min count, sitting at breakfast switched Boost off again. Steps taken inside the window that reach the sleep-in steps setting now count as a wake for the rest of the morning (`LieIn.clearedBySteps`, set in `BoostActivityMonitor`). Each source is judged at the time its windows end: Health and the pedometer now, the Garmin face at its newest counter reading (up to 12 min old) and the Apple Watch at its newest minute. A count clears only when it starts at or after the window start, so steps before night end never do. The failsafe window started at the learned night end, up to 90 min after the configured one, which left that stretch unprotected while the detector read AWAKE. Both lie-in checks now start at the configured end and still end the sleep-in hours after the learned one (`LieIn.window`). The sleep detector averages heart rate over the 5 min ending at the cycle, and a watch whose batch lands just after the loop left that window empty on every cycle while the feed still counted as live, so neither the HR rule nor the drought rule could start sleep. With a live feed and an empty window, the detector now averages the 5 min ending at the newest sample, once per batch, so a batch is never counted twice towards the HR wake streak. In Trio this reaches the Garmin face, whose messages do not run the detector. Direction: the wake from steps adds insulin, since Boost stays on after someone has got up; the earlier window start removes it in the morning, between the configured and learned night ends, at under the sleep-in steps; the heart-rate change mostly adds SLEEPING, which closes the Boost gate, and can end sleep sooner when a late batch is above the wake floor. Evidence: the AAPS cohort replay of the same detector line (`boost-experiments/backtesting/scripts/2026-12-sleep-hr-window`, 12 users, 26 October to 6 December 2026) left 7 users identical; the user with late Garmin batches gained 36.7 min of SLEEPING a night [6.5, 78.8] and the others changed by at most 6.8 min a night. Trio's detector has matched the Kotlin on every cycle of the no-HR replay since 18 November; the heart-rate replay has not been run against Trio's copy. Not covered, as in AAPS: a watch that batches late on a one-minute loop. Tests: `SleepBatchedHrTests` and `LieInTests` (core); the two that need the fix fail against the old detector.
- Boost's dynamic ISF removed, 8 December 2026, by the owner's decision: Boost uses the ISF Trio presents. Removed: Use TDD, Autosens without TDD, BG cap, velocity, the adjustment factor and circadian ISF (which AAPS 6.4.0 also removed, `a558eb1d0f`), the `BoostISF` glue and its tests, the per‑BG prediction ISF in stock oref, the velocity reconcile and its alert, and the `CircadianISF` core file. In active mode the V1 engine is given Trio's ISF, as stock oref works it out (override, autosens, Trio's Dynamic ISF ratio or a temp target's ratio), times 100 ÷ the activity profile %, as its ISF at target with BG impact 0, and the ratio stock oref applies to basal (autosens, none under Trio's Dynamic ISF unless Adjust Basal is on). The engine also uses that ratio, as it always has, to shift the target (sensitivity raises and resistance lowers it, both always on in the engine, where stock shifts only when the profile's switches are on and then by Trio's dynamic ratio) and to set carb absorption time; so under Trio's Dynamic ISF with Adjust Basal off Boost makes no autosens target shift, and the autosens ratio in the reason and the Nightscout record reads 1, unless the engine's hypo-target raise sets it, while the ISF has moved. Under Trio's logarithmic Dynamic ISF stock forecasts use a per-predicted-BG ISF; the engine's are flat at the current ISF. The engine's text is unchanged: with BG impact 0 its prediction ISF and `future_sens` return that ISF at every BG, and Trio passes `enableCircadianISF` false. The engine's ML models get a TDD of 0, as AAPS gives them without TDD-based ISF; with Use TDD on they used to get the TDD times the adjustment factor, so for those people the hypo and meal models see a different input. The normal target stays as the threshold above which a temp target switches Boost off, renamed High temp target above. The Nightscout record keeps its ISF fields, as AAPS writes the same record, with `useTdd` false and no velocity. This replaces the change of the same day that made Boost's ISF follow Trio's Dynamic ISF setting (`f9cf87b3b`, reverted in this commit). Direction: each Boost-active person now doses with the ISF stock Trio would use. A person who had Use TDD on moves from the TDD-derived ISF to Trio's: in the 6 December field log that was 11 to 30 mg/dL/U against a profile ISF of 150 to 206, so much less insulin there; a person with Use TDD off, Autosens without TDD on (the defaults) and Trio's Dynamic ISF off already got the profile ISF divided by autosens, so sees no change, except that a temp target which sets its own sensitivity ratio (high temp target raises sensitivity, or low lowers it) now sets the ISF and basal ratio as it does in stock Trio, where Boost ignored it: less insulin under a high exercise target with that switch on, more under a low one. A person with Trio's Dynamic ISF on (logarithmic or sigmoid) used to get the profile ISF divided by autosens; they now get Trio's dynamic ISF, which strengthens as BG rises (more insulin at high BG than the flat ISF they had) and whose level at target depends on TDD against the profile ISF, and their basal and target ratio move from autosens to 1, or to the TDD ratio with Adjust Basal on. A person who had Autosens without TDD off used to get the flat profile ISF and a ratio of 1; autosens now applies, as in stock. Stock Trio, Boost off or shadow, is unchanged: the parity goldens did not move. Checked by a unit test that Boost active gives the ISF stock Trio presents with Dynamic ISF off, logarithmic and sigmoid; a deliberate break, giving the engine the profile ISF, failed it. Not replayed against history, because the settings each Trio user runs are not in the data.
- An override's target switches Boost off, 13 December 2026, by the owner's decision. AAPS closes the Boost gate under a temp target above the normal target and has no override target; Trio now treats an active override's target the same way when no temp target is set, so an override above High temp target above (unless Allow Boost with High Temp Targets is on) leaves only the regular oref1 SMB, as a high temp target does. A temp target, when set, decides over the override, as it does for the engine's targets. Direction: less insulin, for a person who runs an override with a target above that setting. Reported from a user's field log on 13 December, where an exercise override with a 50% insulin setting kept Boost dosing. Checked by a unit test of the gate (an override above and at the setting, an override not in use, the allow switch, and a temp target taking precedence); removing the override branch failed it. Not replayed against history, since the override targets people set are not in the data.
- Boost 6.4.3 on AAPS 4.0.0, 15 December 2026 (tag `4.0.0-boost-6.4.3` on Diabettech/Boost, three changes since 6.4.2). The early meal primer no longer opens on a slowing rise: the latest 5-min change must also be at least the short average change (`b7aaacdec7`). It only holds back or delays a primer, which can still open on a later cycle of the session; in the AAPS cohort replay (boost-experiments `57c8c5d`) it blocked 64 of 1,265 openings, 23% of which were followed by a confirmed meal within 45 min against 47% of the rest. A genuine wake ends the morning lie-in for the rest of the morning for every reader (`783adfa13c`). Trio's night mode already read the gate's lie-in, which a wake ended, so here the change reaches the inactivity hold, which read the step count alone and came back once the 60-min steps fell under the setting. The lie-in decision is now one function (`LieIn.active`) that the gate, night mode and the inactivity hold share; the first steps that clear it set the wake time and later steps do not move it; and the wake time is stored (`boost.lastGenuineWakeMs` in UserDefaults), so a restart no longer brings the lie-in back. Direction: more insulin than before, since after a wake the inactivity raise can apply inside the lie-in hours, and after a restart the gate and night mode stay open where they used to close until the steps cleared again. In the AAPS cohort logs (boost-experiments `50bdbed`, 12 participants, 119 participant-days) the lie-in was still on after a genuine wake on 147 five-minute slots; the insulin was not replayed, there or here. The Boost record names a low suspend at night as a low suspend (`7165cc36b8`): in Trio a V1 low suspend while the detector read SLEEPING was recorded as `sleep`, and is now `lgs_threshold` or `low_suspend`. The suspend headline gives the lowest forecast and the suspend level from V1's suspend line, in the reader's units, and names the setting's value only where the level differs from it; the dosing ISF is shown only where it differs from the ISF; and the uploaded oref text drops V1's dosing sensitivity sentence, which is in mg/dL and repeats the summary. No dose change from the record. Analysis that groups by `limitedBy`, or reads "Dosing sensitivity" from an uploaded reason, has a boundary at this change. Tests: `PrimerTests.testASlowingRiseDoesNotOpenThePrimer`, `LieInTests` (the field-log morning through `LieIn.active`, and a wake ending the lie-in for every reader), and two `BoostRecordTests`; the primer and lie-in tests fail with their conditions removed. The monitor's wiring (the inactivity hold reading `LieIn.active`, the first-wake guard) and the seam order have no test, and nothing tests that the wake time survives a restart, as in AAPS. 6.3.4's Reset and Re-run followed the same day (next entry).
- Boost 6.3.4's Reset auto-config values and Re-run auto-config, and the base engine's SMB sizing on screen, 15 December 2026 (AAPS `2983abbd2f` and 6.4.2 `6a9c0aee4b`). With these, `BoostVersion.synced` is 6.4.3. Two entries under Advanced Boost, Auto-config. Reset puts every managed setting that gives more insulin than its factory default back to that default (for the primer's temp-basal route that means off; Hypo Caution, which AAPS counts as raised when lower, cannot go below its Trio default of 1.0) and leaves lowered ones; it clears the re-derivation's baselines and pending votes, keeps the written ledger, and records the reset even when nothing was raised. Re-run is allowed straight after a reset while nothing is above its default, or 5 days after auto-config last ran (the later of the last re-derivation and the last re-run). It runs first set-up again, from the last 14 days and with its TBR guard, for the settings at their current default, keeps every other value, and lets a 60-minute cumulative cap that auto-config owns follow the new caps (`followCumulativeCap`, now shared with the weekly re-derivation). Both screens list every managed setting now and after and write nothing until the person confirms. Trio differs from AAPS in how Re-run writes: AAPS clears the resolved marks and calls onboarding, where Trio writes the plan that `BoostV5AutoConfigApply.planRerun` works out (the same function the preview shows) and marks every setting resolved; a cap Re-run writes loses its slider-set flag, since it is auto-config's again, and a cap at its default is set from history even where that flag was on. Re-run needs Boost Active, as first set-up does. The managed settings Trio does not have (the tranche threshold, which Trio does not derive) are absent. Boost Bolus Cap, Boost Insulin Required % and Boost Scale Value are now on the Advanced Boost screen under Boost base-engine SMB sizing, as AAPS 6.4.2 put them; auto-config sets the bolus cap and nothing showed any of the three. Direction: Reset gives less insulin or the same; Re-run gives more insulin wherever history derives a value above the default. The TBR guard holds raises of the meal caps and the cumulative cap; the Boost Bolus Cap (from the pump's max bolus) and the primer are set from history as on a new install, as in AAPS. Nothing changes without the person's confirmation. A Reset not followed by a Re-run keeps the written ledger, so the weekly re-derivation reads a switch or primer Reset put back as the person's own and leaves it there; every such case gives less insulin, and AAPS behaves the same. Tests: `AutoConfigRerunTests` (core, the AAPS `AutoConfigRerunTest` cases on Trio's defaults); the APSManager actions and the screens have no test.
- **Flat‑CGM (`sensorQualityOk`) gate** — AndroidAPS only ever engages this for Libre 1; Trio's glucose layer carries no sensor‑type, so it is inert (matches non‑Libre‑1 behaviour).
- **Boost time‑window, TDD sensitivity adjustment (24 h / 7 d), TT‑sensitivity on ISF** — present in AndroidAPS but **disabled** in the reference build, so they were not ported; since 8 December 2026 Boost has no ISF model of its own and takes Trio's (entry above), so they no longer apply.

**Consciously N/A (AndroidAPS‑platform‑specific or NS‑telemetry‑only — no Trio dosing analog):**
- **Recovery temp‑target auto‑cancel matched to Boost's own start time** (`637e4dd3fd`) — AAPS inserts a post‑exercise recovery temp target and, after a hypo rebound, cancelled any ACTIVITY target, including one the user had set. Trio's Boost never writes or cancels a temp target: the recovery target is carried in the post‑exercise state only. There is no cancel to restrict.
- **Step‑source availability guard** (`fb3312a1e1`, F1/F9) — keys on Android `TYPE_STEP_COUNTER previousStepCount == -1` (hardware sensor dark since boot); Trio reads HealthKit (no such state). The behavioral intent — don't assert a lie‑in on absent step data — is already covered: `BoostV5Adapter.sleepInActive` requires a fresh (≤30 min) snapshot. The INACTIVE‑branch guard affects only the classifier's `profilePercent`, which Trio never wires to dosing (shadow telemetry).
- **Intraday step banking** (`606c311d56`) — guards an Android in‑memory phone‑counter that can reset before local midnight; HealthKit stores absolute per‑source samples that are stable once a day closes, so there is no resettable counter to bank. Its intent (a completed day is never revised *down*) is covered by the hold‑higher `merge` (revise‑up‑only) ported from `ecec9075b5`.
- **HR pipeline hardening** (`729788d733`, F4/F5/F6) — the wear watchdog re‑registers an Android `Sensor.TYPE_HEART_RATE` listener (N/A; Trio HR is HealthKit‑managed); the HR‑feed dark tracker, step‑feed‑edge breadcrumb, 5‑min HR max/min, and minGuardBG source attribution are NS RT / diagnostic telemetry, which the port defers by policy (reason‑tag design, not per‑field NS RT emission). No dosing effect.
- **Pure NS `boostV5_*` RT fields** (`6067ec9a6d`, `2554b7f963`, `e0f18ddd0e` shadow field) — the underlying *behaviors* (confirm‑gate refactor, cumulative‑cap enforcement, composed‑floor computation) are ported; only the every‑cycle NS RT visibility fields are not (Trio surfaces state via the compact reason tag).
- **Simple Mode pref masking** (`4dba4d534b`, `1629141b38`) — Simple Mode is an AndroidAPS preference‑masking layer with no Trio equivalent; the follow‑up raw‑read bypass across the shadow + HealthConnect ingest paths is likewise N/A (Trio has no Simple Mode, and reads activity/HR from HealthKit rather than HealthConnect).

## Testing

Two layers: deterministic **unit tests** of the pure core, and **backtests** that replay the port
over large volumes of real captured data and golden‑master it against the AndroidAPS reference.

### Unit tests

`BoostV5Core` ships ~190 unit tests (state machine, gates, DynISF, ML feature builder + ring buffer, sleep detector, history tracker, night mode). Run them with:

```sh
cd BoostPort/BoostV5Core && swift test
```

The full app is built with `xcodebuild` against the Trio workspace as usual.

### Backtests against real captured data

The port is replayed locally over real device data and checked, cycle‑by‑cycle, against what the
AndroidAPS Boost reference actually computed. Volume matters here — these run over **hundreds of
thousands of real cycles across multiple users**, not synthetic fixtures. All run via `swift test`;
fixtures are gitignored (real glucose/insulin data) and the suites `XCTSkip` cleanly without them.
Full method, results and limits: [`BoostPort/docs/REPLAY.md`](BoostPort/docs/REPLAY.md).

**1. DynISF golden master** (`Tests/BoostV5CoreTests/Replay/DynIsfReplayTests.swift`) — replays the
DynISF/`future_sens` maths over **651,120 cycles across 13 users** (Aug 2025 to Sep 2026, asserts
scoped to the v4.1.5 reference build) captured from the
AndroidAPS **Boost v4.1.5** reference (`boost_decisions` in the local TimescaleDB, exported by
[`BoostPort/sim/export_boost_decisions.sh`](BoostPort/sim/export_boost_decisions.sh)). Per‑profile
divisor fit; out‑of‑scope variants (v4.2–v4.4.2, v3) detected and excluded:

| check | rows | match |
|------|------|-------|
| `variableSens` (end‑to‑end ISF) | 154,585 | **99.98%** |
| `isfTargetV1 × globalScale` | 135,147 | **99.97%** |
| `blendedTdd` / `finalTdd` | 159,302 | **99.78%** |
| `deltaAccl` | 38,021 | **100.0%** |

**2. Engine robustness** (`BoostEngineReplayTests.swift`) — drives the full V5 state machine over the
same **651,120 real glucose trajectories** (per‑user timelines): **0 violations** — no NaN/inf, no
negative dose, none over maxIOB.

**3. Dosing‑delivery golden master** (`V5ShadowReplayTests.swift`) — the dosing‑path check. Replays
the **on‑device V5 shadow** (`openaps.suggested.boostV5_*` in Nightscout deviceStatus, produced by
the AndroidAPS Kotlin V5) through the Swift port's dose‑cap + Phase‑3 safety‑gate stages over
**30,602 cycles across 4 users** (rolling last 10 days; fixture built by
[`BoostPort/sim/fetch_v5shadow.py`](BoostPort/sim/fetch_v5shadow.py)):

Reproducibility note: a few V5 inputs aren't in the telemetry (the velocity 30‑min rise; the
on‑device ML risk model), so the figures below are *as close as the logged data allows* — the
test reports exactly which residuals are missing‑input vs a genuine difference, rather than a bare
"match %". The one stage needing no reconstruction (action multiplier) is exact.

| dosing stage | rows | reproduced | residual is… |
|------|------|------|------|
| action multiplier (per state) | 30,602 | **100.0%** | — (per‑user Aggression knob fitted) |
| iobHeadroom safety brake | 30,602 | **98.8%** | logged `maxIOB` ≠ the gate's input on a few cycles |
| deceleration safety brake | 5,691 | **96.5%** | `deltaAccl` logged at 1–2 dp (formula itself exact) |
| final SMB dose (uncapped states) | 13,778 | **98.7%** | see decomposition below |

The dose row decomposes — and the genuine‑difference count is the number that matters:

| | share | meaning |
|---|---|---|
| exact (velocity factor 1.0) | 61.4% | reproduced outright |
| velocity‑reconciled | 37.2% | a velocity factor ∈ [0.4, 1.0] reproduces it — the 30‑min rise that sets it **isn't logged** |
| opt‑in lever | 0.1% | the device runs a lever this replay leaves off (velocity‑budget floor, primer) |
| ML hypo‑risk brake | 1.2% | device dosed **less**; the post‑action brake needs the on‑device ML model (all such cycles carry ML risk) |
| **genuine port‑vs‑reference difference** | **0.0%** | — |

**What dosing delivery this confirms:** **98.7%** of uncapped doses reproduce within the inputs we
have, and **0%** are a genuine port difference — every residual is an input the offline replay
can't supply (velocity rise, ML risk model) or a lever the replay runs disabled, and all of them
make the *device* dose less, never the port more. The soft safety‑brakes and per‑state action
multiplier reproduce the on‑device AndroidAPS V5 directly, and the engine emits no out‑of‑bounds
dose across 651k trajectories.

The opt‑in bucket separates cleanly by shape and is independent support for two of the 2026‑09
ports, from data not used to build them: ten IDLE cycles above 180 mg/dL dosing exactly 0.5 U with a
base requirement of zero (the velocity‑budget floor's tier hold), and ten OBSERVING cycles inside the
primer's 90–220 mg/dL band graduated from 0.05 to 0.45 U (the primer's scaled ceiling).

**What it does not (honest limits, see REPLAY.md):** the **HARD min‑guard hypo‑gate** (~25% of
cycles) can't be telemetry‑validated — the gate's sanitised input isn't logged (the recorded
`minGuardBG` is oref's raw, unbounded value); and **CONFIRMED/COMMITTED dose caps** are a
configurable Trio setting the shadow doesn't apply, so the capped value isn't reproduced. Closing
both needs a few extra fields in the on‑device shadow log, or Trio's own Shadow mode to emit
`boostV5_*` for a like‑for‑like compare.

**Records:**
- [`BoostPort/docs/REPLAY.md`](BoostPort/docs/REPLAY.md) — backtest method, results, and scope/limits.
- [`BoostPort/docs/TESTS.md`](BoostPort/docs/TESTS.md) — per-suite unit-test results (193 tests, 0 failures).
- [`BoostPort/docs/AUDIT.md`](BoostPort/docs/AUDIT.md) — the adversarial audit passes, findings by severity, and the final verdict.

## Credits & licence

Boost is the work of [@tim2000s](https://github.com/tim2000s). Trio is © the Trio/Nightscout contributors and is licensed under its own terms (see the root `LICENSE`/`README.md`); this port inherits that licence. Built on the work of the OpenAPS, AndroidAPS, Loop, and Trio communities.
