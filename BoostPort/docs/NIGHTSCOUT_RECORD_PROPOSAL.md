# A readable Boost record in Nightscout (proposal, 30 November 2026)

For Boost in Trio and Boost in AAPS together, so that one cycle reads the same in either app.

## Why

A family using Boost in Trio (user R) reported on 30 November 2026 that the loop "said it would microbolus 0.4 U and gave 0.05 U", then "said 1.4 U and gave 1 U", and that it always underdoses. Their records showed something else. Each figure they quoted was V1's suggestion, which the reason text states as `Microbolusing 1.4U`. V6 then replaced it, and the delivered SMB equalled V6's dose on every cycle checked (13:38 to 13:53 UTC: 0.05, 1.0, 0.25, 1.0 U). Over 27 to 30 November the doses V6 chose summed to 53 to 78% of the doses V1 stated, per day, so the family's sense that the loop gives less than it says is right; over the same days time below 70 mg/dL was 7.9 to 17.8%, against 2.5 to 7% on six of the seven days before Boost. The record made a designed difference look like a fault. (These sums include cycles whose SMB was not enacted, so they compare the two engines and are not delivered insulin.)

What makes the record hard to read today:

| Problem | Trio | AAPS |
|---|---|---|
| The dose stated first is V1's, not the dose delivered | `Microbolusing 1.4U` early, `boostV5[active]: … wouldSMB=1.00U` at the end | `Microbolusing 1.05U` early, `V6-ACTIVE drove SMB 0.45U (base would=1.05U…)` near the end |
| Nothing says what limited the dose | Not recorded | Partly, in `boostV5_doseAfterCaps` and `boostV5_doseAfterBrakes`, with no name for the limit |
| Length | About 600 characters | 2,000 or more, most of it auto-config, step-source and shadow telemetry |
| Boost fields outside the text | None; only the oref fields and `reason` | 46 flat fields (`boostV5_*`, `boostVwa_*`, `boostActivityLoad_*` and others) |
| Settings in force | Not uploaded, so a reviewer cannot see Use TDD, velocity or the caps | Partly, inside the auto-config tokens |
| Escaping | `>=` and `<` arrive as `&gt;=` and `&lt;` | Plain |
| ISF stated twice, differently | `ISF: 60→42.40` then `ISF: 42.4` and `Dosing sensitivity: 40.23` | `Dosing sensitivity: 28.506535494977893` unrounded |

## The proposal

Two parts, written by both apps from the same definitions: a short reason for people, and one structured `boost` object for review tools. Diagnostic tokens leave the reason and go into `boost.debug`.

### 1. The reason, for people

A fixed order of labelled parts, separated by ` | `, with the headline first. The headline states what was delivered and the single thing that decided it.

```
<HEADLINE> | Glucose: <bg> <arrow> <delta>/5min, heading to <eventual> | Insulin: IOB <iob> U, COB <cob> g | Sensitivity: ISF <used> (profile <profile>), dosing ISF <dosing> [| Boost off: <what closed the gate>]
```

The headline has three forms:

- `Gave <smb> U now + <rate> U/h for <min> min. <phase in words>. <why this amount>.`
- `No extra insulin: <reason>.`
- `Stopped insulin: <reason>.` (zero temp for a low)

The phase in words replaces the state names on screen; the state name stays in the structured object.

| V6 state | Words |
|---|---|
| IDLE | No meal seen |
| OBSERVING | Watching a rise |
| CONFIRMED | Meal confirmed |
| COMMITTED | Meal under way |
| RECOVERING | After the meal |
| V6 standing aside (asleep, night window, lie-in, gate closed) | Night or sleep rules (V1 dosing) |

"Why this amount" names the binding limit, from one fixed list shared by both apps:

| `limitedBy` | Words |
|---|---|
| `none` | The full calculated amount |
| `v6_sizing` | Boost's meal sizing |
| `non_meal_cap` | No more than the standard dose until a meal is confirmed |
| `committed_cap`, `confirmed_cap` | The meal-dose limit of {x} U |
| `post_rescue` | Held back after a recent low |
| `max_iob` | Insulin on board at its limit ({x} U) |
| `max_bolus`, `smb_minutes` | The per-dose limit of {x} U |
| `cumulative_60m` | {x} U given in the last hour, the hourly limit |
| `tranche_hold` | {x} U held to see if the rise continues |
| `low_suspend`, `predicted_low` | Low predicted |
| `sleep`, `night_window`, `lie_in`, `gate_closed` | Night or sleep rules |
| `smb_off` | Microboluses off (setting, schedule or temp target) |
| `v6_brake` | Boost's brakes (hypo caution, the velocity factor or a gate reduction), with `brake` naming which |
| `max_iob_headroom` | Boost's insulin-on-board ceiling, min(Boost max IOB, max IOB), distinct from oref's `max_iob` |
| `recovery_tt` | The SMB or rate limit under Boost's post-exercise recovery target (AAPS 6.4.0; not yet in Trio) |
| `high_tt` | A high temp target switched Boost off |
| `night_mode` | Night mode suppressed the SMB |
| `smb_interval` | Too soon after the last bolus (the SMB interval) |

Some things raise the dose rather than limit it, and decide it as much as a limit does. They go in a second list, `raisedBy`, which can hold more than one value:

| `raisedBy` | Words |
|---|---|
| `inactivity` | Raised to {x}% for low activity (the INACTIVE profile) |
| `brake_floor` | The composed brake floor |
| `velocity_budget` | The high-glucose hold |
| `primer_bolus`, `primer_temp` | The early meal primer |
| `boost_scale` | V1's Boost scale |

The headline names the raise when there is one: `Gave 0.60 U now. No meal seen. Raised to 130% for low activity.` On 30 November AAPS user Q ran at INACTIVE 130% on 34 to 41% of cycles over four days from a phone step count of zero, which the current record does not make visible.

Where V6 replaced V1's dose, the headline says so once: `Gave 1.00 U now (standard dose would be 2.00 U).` V1's `Microbolusing X U` line is renamed `Standard dose X U` wherever it survives.

Worked examples from R's record (values as uploaded; the `limitedBy` shown is what the field would hold, since Trio does not record it today):

13:53 UTC, current text (abridged): `Autosens ratio: 1.00, ISF: 60→42.40, Dosing sensitivity: 40.23 weighted on predicted BG due to COB;COB: 80.7, Dev: 126, BGI: -8.97, … Eventual BG 331 &gt;= 110, max_iob 8, UAM Boost 1: 1.24; … SMB equals 2.03; insulinReq 2.87; standardMaxBolus 0.5. Microbolusing 2U. … boostV5[active]: state=COMMITTED score=0.86 wouldSMB=1.00U; …`

Proposed:

```
Gave 1.00 U now + 3.5 U/h for 30 min. Meal under way. Boost's meal sizing (standard dose would be 2.00 U). | Glucose: 195 ↑ +15/5min, heading to 331 | Insulin: IOB 5.1 U, COB 81 g | Sensitivity: ISF 42.4 (profile 60.0), dosing ISF 40.2
```

13:38 UTC, proposed:

```
Gave 0.05 U now. Watching a rise. Boost's meal sizing (standard dose would be 0.40 U). | Glucose: 164 ↑ +8/5min, heading to 298 | Insulin: IOB 4.7 U, COB 96 g | Sensitivity: ISF 57.8 (profile 60.0), dosing ISF 53.5
```

Targets: headline under 160 characters, whole reason under 400. Plain text only, no HTML escaping.

### 2. The `boost` object, for review tools

One nested object inside each uploaded determination, at `openaps.suggested.boost` and, for the enacted cycle, `openaps.enacted.boost`, with the same keys in both apps (agreed with AAPS on 30 November: AAPS writes it in LoopPlugin's `.with { }` block, and a top-level key would need a change to AAPS's devicestatus table). The full settings travel only in `suggested.boost`. Both apps re-upload the last enacted determination until the next enactment, so a tool summing `enacted.boost.dose.deliveredSmbU` deduplicates by `deliverAt`. `gate.closedBy` is `night_window` (the clock), then `sleep` (the night-mode period by HR or steps, or V6 SLEEPING), then `high_tt`, then `lie_in`; `night_mode` is only a `limitedBy` value, night mode turning the SMB off. Absent values are omitted, not zero. The example uses the 13:53 UTC cycle where Trio uploaded the value; the ISF at target, the limits and the steps are illustrative.

```json
"boost": {
  "schema": 1,
  "app": "trio",
  "version": "6.3.3",
  "mode": "active",
  "dose": {
    "proposedSmbU": 1.00, "deliveredSmbU": 1.00, "v1SmbU": 2.00, "v6SmbU": 1.00,
    "tempRateUh": 3.5, "tempMin": 30,
    "doser": "v6", "limitedBy": "v6_sizing", "limitU": null, "brake": null, "raisedBy": [],
    "heldU": 0.0, "releasedU": null
  },
  "meal": { "state": "COMMITTED", "score": 0.86, "ageCycles": 5, "announced": true },
  "gate": { "open": true, "closedBy": null, "sleepState": "AWAKE", "lieIn": false, "postRescue": false },
  "glucose": { "bg": 195, "delta": 15, "eventual": 331, "iobU": 5.126, "cobG": 80.7 },
  "isf": {
    "profile": 60, "atTarget": 45.0, "current": 42.4, "dosing": 40.2,
    "useTdd": true, "tdd": 43.25, "velocityPct": 100, "autosens": 1.0, "activityPct": 100
  },
  "limits": { "maxIobU": 8, "boostMaxIobU": 8, "committedCapU": 1.0, "confirmedCapU": 2.5, "smb60mU": 2.25, "cumulativeCapU": 10 },
  "ml": { "hypoRisk": 0.02, "mealLikely": 0.54 },
  "steps": { "available": true, "feed": "health", "last60": 812 },
  "settingsHash": "<16 hex characters>",
  "debug": "<the current diagnostic tokens, unchanged>"
}
```

Schema notes settled while building (30 November 2026): `meal.ageCycles` counts loop cycles, as both engines do, since minutes would be wrong on a one-minute CGM; `glucose` carries what the summary states, in mg/dL; `isf.velocityPct` is the effective value (0 with TDD-based ISF off); `limitU` is set where the limit has a value (the caps, the hourly limit). In the uploaded reason the summary is followed by ` || ` and the algorithm's own reason, which keeps the values Trio and Nightscout clients parse from it (minPredBG, Eventual BG, the mmol/L conversion). Boost's own tokens stay after it for one release, as AAPS keeps its flat fields, because the database extractor reads `boostV5[...]` from the reason; `boost.debug` holds the same tokens.

Agreed with AAPS on 30 November 2026: `brake` values are `hard_gate:<gate name>`, `spike_cap`, `iob_headroom`, `post_action_risk`, `deceleration`, `sensor_quality` and `velocity` (Trio cannot yet name `velocity`); the summary arrow, from the delta in mg/dL per 5 minutes, is ↑ above +5, ↗ above +2, → from −2 to +2, ↘ down to −5 and ↓ below; ISF in the summary has one decimal; `settings` is a flat map by each app's own preference key, with `autoConfigSet` listing the keys auto-config wrote that still hold its value (AAPS sends it; Trio omits it for now); AAPS rewrites "Proposes" to "Gave" and fills `deliveredSmbU` when the pump reports the SMB; a V6 failure in AAPS records `max_bolus` with `limitU` at the base oref amount (Trio's V6 cannot fail that way).

Shorter reason, agreed with AAPS on 30 November 2026 at the owner's request (Nightscout shows the whole reason, unformatted, in the OpenAPS pill and the Day to Day report): Boost's own tokens leave the uploaded reason and live only in `boost.debug`; the summary has no Safety part, since the headline names what held the dose, and adds "Boost off: <night window | asleep | lie-in | high temp target>" only when the gate is closed; a tranche hold reads "<X> U held to see if the rise continues" (no time, which would overstate what is left on later cycles) and a release "Includes <Y> U released from the earlier hold", from `dose.heldU` and the new `dose.releasedU` (omitted when zero). This replaces keeping Boost's tokens in the reason for one release. Trio strips them only from the uploaded copy, cutting at the first ` boostV5[`, and keeps them in its stored reason for local tools. The database extractor reads `boost.debug` and the record before the reason.

Settings: the full Boost settings (every value on the Boost screens, with whether the person or auto-config set it) are uploaded once a day and on every change, as `boost.settings` with a hash, so each cycle carries only the hash. This closes the gap that left R's Use TDD, velocity and caps unknown.

### 3. Keeping existing readers working

AAPS keeps its flat `boostV5_*` fields for one release beside `boost`, so the database extractor and the published reports keep working; the extractor reads `boost` first and falls back. Trio has no flat fields to keep. The text in `boost.debug` carries every token that leaves the reason, so nothing a reviewer reads today is lost.

## Decisions needed before building

1. Settled for AAPS (boostv4, from `wip-6.4.0` 70bad7d51b): a `@Serializable` nested class reaches Nightscout as a nested object, since `suggested` is written from `DetermineBasalResult.json()`. A field on `RT` costs registers at every `RT(` call site, which `RtFieldCountTest` pins, so the object is held on `DetermineBasalResult` or built in the plugin and added as a `boost` key in `LoopPlugin`'s `.with { }` block or in `DetermineBasalResult.json()`. Trio adds it to its devicestatus upload.
2. Delivered or proposed. AAPS applies `applyBolusConstraints` and pump-step rounding in `LoopPlugin` after the reason is written, so the APS record cannot know the final amount. The field is `proposedSmbU` in the APS record, and `deliveredSmbU` is filled from the enacted result where the app has it (Trio's `enacted.units`, AAPS's enacted request). The headline says "Gave" only from the enacted value and "Proposes" otherwise.
3. The `limitedBy` and `raisedBy` lists. Each app must set it at the point where the binding limit is applied, which touches the seam in `OpenAPS.swift` (Trio) and `applyV6OverrideCaps` and its callers (AAPS). Recording which limit bound changes no dose, so it is a medium-tier change, but it sits beside dosing code and its tests must show the delivered dose is unchanged on replay.
4. The plain-language wording, which should be checked with one or two families before it is fixed.
