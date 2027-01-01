# Trio &nbsp;&nbsp;&nbsp;[![Discord](https://img.shields.io/discord/1020905149037813862?label=Discord&logo=discord&logoColor=white&color=5865F2)](https://discord.triodocs.org)

## Boost in Trio

This branch is Boost-in-Trio: Trio with the Boost meal logic from
[Boost in AAPS](https://github.com/Diabettech/Boost) (6.4.5.2), maintained by Diabettech. It is not a
release of, or supported by, the Trio project. You build it yourself and you are responsible for how
you use it. [BOOST.md](BOOST.md) describes the port in detail, including how steps and heart rate are
used and what differs from AAPS.

### Settings

The Boost settings are under Settings › Features. They do not appear in the settings search.

| Where | What is there |
|---|---|
| Boost (V6) | Off, Shadow or Active. Shadow logs what Boost would have done and doses as plain Trio. |
| Boost V6 Tuning | Aggression, Hypo Caution, Boost max IOB and Allow Boost with High Temp Targets. |
| Boost Night Mode | Overnight SMB limits. |
| Advanced Boost Settings › Auto-config | Run auto-config now, described below. |
| Advanced Boost Settings › Latest Boost cycle | What Boost decided on the last loop, in words. |
| Advanced Boost Settings › Dosing (advanced) | Sensitivity, the meal dose caps, the switches (Fast-carb confirm, Phase-3 composed brake floor, Confirm sooner, Velocity-budget floor), the primer and the confirm tranche. |
| Advanced Boost Settings, other sections | Night Mode timing and gating (with the high temp target that switches Boost off), V6 Pre-Meal, and Exercise (steps, heart rate, post-exercise). |

Each setting shows its description under its title. The SMB basal minutes settings are Trio's own,
under Settings › Algorithm › Super Micro Bolus (SMB). The first time Boost runs in Active mode it
lowers a value above 15 (standard) or 20 (UAM) to those, once, and shows a "Boost SMB limits" alert.
After that they are yours to change.

Boost max IOB defaults to 12 U. Every Boost dose is already held to your Trio max IOB, so at 12 Boost
follows your max IOB up to 12 U. Set a lower value to keep Boost doses below it.

### Auto-config

Auto-config sets Boost's V6 settings from your own history, so you do not have to tune them at the
start. It runs only with Boost in Active mode. The first setup needs 1,500 glucose readings in the last 14 days, the oldest
of them at least 7 days old, and uses those 14 days. Until there is enough history
it is tried again on each loop cycle. Straight after the first setup, and then every 7 days, a weekly
check runs on the last 28 days. The first weekly check only records where the meal dose caps, Aggression
and Hypo Caution sit, so it does not move them; it can still work out the cumulative cap and the
primer again, switch the fast-carb fast-path or aggressive early confirm off, and move the primer to
a temp basal.

It reads your time below 70 mg/dL (3.9 mmol/L) and below 54 mg/dL (3.0 mmol/L), your total daily
dose (the window's total divided by its days), the size of your SMBs and your manual boluses.

At the first setup, a setting you have changed yourself is kept. A value counts as yours when it is
different from every default Boost has shipped; for the two meal dose caps and the cumulative SMB cap, moving the slider at all
also counts. The weekly check does not replace Aggression, Hypo Caution or the two meal dose caps. It
moves them with the change in the value it derives: Aggression and Hypo Caution by the same amount,
and the confirmed and committed meal dose caps by the same proportion. A value you set therefore keeps its
distance (or, for a cap, its ratio) to the derived one. The cumulative SMB cap and the primer are
worked out again from the caps, unless you have set them yourself. A switch you have set is never
changed.

What auto-config did is shown once, as a "Boost V6 auto-config" alert after the first setup when it
wrote something or held a raise. Weekly checks write only to the log. Run auto-config now lists what
each setting did.

#### Low-glucose bands

| Band | Your time below range |
|---|---|
| Well controlled | below 70 under 1.5 % and below 54 under 0.3 % |
| Default | neither of the other two |
| Hypo-prone | below 70 over 6 %, or below 54 over 1.5 % |

#### What it sets

| Setting | How it is set | Range at first setup | At the weekly check |
|---|---|---|---|
| Aggression | 1.0; 0.92 when time below 70 is over 4 %; 0.85 when hypo-prone | 0.85 to 1.0 | Moves by the same amount as the derived value, at most 25 % of its value in one check. A new value must come out twice in a row. Never raised above 1.0. |
| Hypo Caution | 1.0, plus 0.25 for each point that time below 70 is over 4 %, plus 0.5 for each point that time below 54 is over 1 %, rounded to 0.1 | 1.0 to 2.0 | Moves by the same amount as the derived value, at most 25 % of its value in one check. A new value must come out twice in a row. |
| Meal dose cap, confirmed | The larger of your 90th percentile manual bolus (with at least 10 of them) and your 95th percentile SMB | 1.5 to 7.5 U | Moves in proportion to the derived value, at most 25 % in one check. A change of 0.47 U or less is not written. |
| Meal dose cap, committed | The larger of your 75th percentile SMB and your daily dose divided by 40 | 0.25 to 5.0 U | As the confirmed meal dose cap. A change of 0.07 U or less is not written. |
| Cumulative SMB cap (60 min) | The confirmed meal dose cap plus twice the committed meal dose cap | 1.0 to 10.0 U | Worked out again from the two meal dose caps |
| Acceleration primer (Early primer ceiling) | The committed meal dose cap times 0.75 (well controlled), 0.6 (default) or 0.375 (hypo-prone) | Up to the committed meal dose cap, and at most 2.5 U | Worked out again from the committed meal dose cap. A change of 0.056 U or less is not written. |
| Primer delivery (bolus or temp basal) | Bolus when well controlled, temp basal otherwise | | Temp basal after one check that is not well controlled. Bolus again only after two well-controlled checks in a row, and only when auto-config set the temp basal. "Force primer as bolus" overrides it, and auto-config never changes that setting. |
| Fast-carb fast-path (Fast-carb confirm) | On, except when hypo-prone | | Off on the first check that does not allow it. On again only after two checks in a row that allow it. |
| Aggressive early confirm (Confirm sooner) | On only when well controlled | | As the fast-carb fast-path |
| Velocity-budget floor (high tail) | On only when well controlled | | Not checked again |
| Standard dose cap | Copied from your Trio maximum bolus | 0.1 to 10.0 U | Not checked again |

From 16 December 2026 auto-config also sets the confirm tranche release threshold (Tranche release
threshold), as AAPS does. It reads 45 days of the meals Boost confirmed, and needs at least 15 of them
that can be labelled large or small, with 5 of each. The threshold starts at 0.48 and auto-config only
raises it, so the held part of a confirmed dose is released less often. It is worked out at first setup
and on every weekly check, and at Re-run while it is at 0.48. A value you set yourself is kept. It matters only with
the confirm tranche switched on, which is off by default.

A check with less than 7 days or 1,500 glucose readings changes nothing and is skipped. It does not
reset a run of two checks. After the first setup, the weekly check can move a setting outside the
range of the first setup, as far as the setting's own limits.

#### Limits on adding insulin

Your time below range decides whether auto-config may add insulin, not only how much.

- When time below 70 is over 4 %, or time below 54 is 1 % or more, auto-config holds changes that
  add insulin.
  - At the first setup the confirmed, committed and cumulative caps are not raised. The new value is
    shown as a suggestion only and is not written later. The primer is still set up, and it is given
    as a temp basal.
  - At the weekly check a rise in any cap, the primer or Aggression is held, and so is a fall in Hypo
    Caution. The held change is kept and is written at a later check when time below range is back
    under these limits.
  - At the weekly check the fast-carb fast-path and aggressive early confirm are not switched on
    while this holds. At the first setup the fast-carb fast-path stays on unless you are hypo-prone,
    so with time below 70 between 4 % and 6 %, and time below 54 at most 1.5 %, it is left on.
  - Changes that give less insulin always go through.
- Aggressive early confirm and the velocity-budget floor also have a live check. They work only while
  your time below 63 mg/dL (3.5 mmol/L) over the last 14 days is under 2 % and your time below 70 is
  under 3.5 %. With fewer than 1,000 glucose readings in the 14 days, both stay off. The check is
  done every hour, but only while Confirm sooner or the Phase-3 composed brake floor is switched on.
  With the velocity-budget floor on and both of those off, the check never runs and the floor never
  acts: a known fault, which errs towards less insulin.
- Auto-config never raises Aggression above 1.0.

Your time below range does not change how the caps are sized. That comes from your SMB sizes and
your daily dose. It decides whether a higher value may be written, and the size of the primer.

#### Run auto-config now

Advanced Boost Settings › Auto-config › Run auto-config now runs the weekly check straight away, on
the last 28 days, and restarts the 7-day clock. It needs Boost in Active mode, the first setup
finished, and 24 hours since the last weekly check, scheduled or run by hand (one skipped for too little
history counts). The wait is there because each check moves a setting by at most 25 % of its value
and some changes wait for two checks to agree. Its dialog has an "Override hypo
protections" switch, off each time the dialog opens. With it on, that one run does not apply the
limits on adding insulin above to the caps, Aggression, Hypo Caution, the cumulative cap, the primer
or the two switches. The other rules and every setting's own limits still apply, and scheduled
checks never take the override. This can add insulin, and only when you choose it.

### Tools

Four web tools describe Boost 6.4.5 as it runs on AAPS. Trio's Boost follows the same dose logic, with
the differences listed in [BOOST.md](BOOST.md) under "Faithfulness, and what is intentionally
different", so they are useful here too.

- [Simulator](https://diabettech.github.io/Boost/boost_simulator.html): how Boost sizes a dose from a
  glucose level, trend and IOB.
- [Analyser](https://diabettech.github.io/Boost/boost_analyser.html): reads your own Nightscout data and
  compares Boost 6.4.5 with the system you used before it, or the one you use now. It reads a Trio
  Nightscout. Records from this branch carry Boost version 6.4.5.2, which it labels "Boost 6.4.5";
  records from Trio without Boost are labelled "Trio". It was checked against Trio's upload format
  with made-up records and has not yet been run on a Trio user's data.
- [Tuning Guide](https://diabettech.github.io/Boost/boost_tuning_guide.html): what each setting does.
- [Settings Map](https://diabettech.github.io/Boost/boost_settings_map.html): every setting at the step
  of the dose it acts on, and which way it moves the insulin.

The tools use the AAPS names for settings. Most match Trio's. These are the ones named differently:

| In the tools (AAPS) | In Trio |
|---|---|
| Insulin budget scale | Sensitivity |
| SMB Reduction Factor | SMB scale |
| DynISF normal target | High temp target above |
| Fast-carb fast-path | Fast-carb confirm |
| Aggressive early confirm | Confirm sooner |
| Force bolus primer | Force primer as bolus |
| Acceleration primer (U) | Early primer ceiling (U) |

Trio has no Boost dynamic ISF settings (Boost uses the ISF Trio presents), so those parts of the
tools do not apply. The Analyser's replay form starts from the settings a record carries under
their AAPS names. Trio uploads them under its own names, so for a Trio record the form holds the
engine's defaults and the values need entering by hand, even though the page says they start from
your own settings.

## Introduction

Trio is an open source automated insulin delivery (OS-AID) system for iOS based on the OpenAPS algorithm, with [adaptations for Trio](https://github.com/nightscout/trio-oref).

Trio builds on years of work from the #WeAreNotWaiting diabetes community. Trio emerged from that broader body of work and is now developed as its own independent open-source project with the backing and support of the Nightscout Foundation. Since then, it has seen substantial contributions from many developers, resulting in a wide range of new features and enhancements.

Its roots trace back to Ivan Valkou’s [FreeAPS X](https://github.com/ivalkou/freeaps), an iPhone implementation of the [OpenAPS algorithm](https://github.com/openaps/oref0), as well as subsequent community development (later known as iAPS), the [LoopKit](https://github.com/LoopKit) set of tools for building AID systems on iOS, and a broad set of open source pump and CGM drivers developed by the wider OS-AID contributor community.

Trio is developed in active collaboration with the wider open source AID ecosystem across both iOS and Android. The project is committed not only to building Trio itself, but also to enabling collaboration across communities, platforms, and contributor groups in support of stronger and more accessible OS-AID solutions.

In parallel, Trio contributors are actively involved in collaboration with researchers and healthcare professionals to help push the boundaries of what open source AID can achieve.

Trio continues to evolve through contributions from developers, testers, documentation writers, translators, and community members across the open source diabetes ecosystem.

### Mission

Trio aims to make open source automated insulin delivery safer and more accessible for people with diabetes who are willing to learn, including those supported by experienced users and healthcare professionals, while continuing to support the experienced users and contributors who help build and improve it.

### Target Audience

Today, Trio primarily serves:
- people with diabetes (PwD) who are experienced users and want a highly configurable system they can fine-tune
- PwD who already have good control and want a system that requires less day-to-day intervention
- PwD coming from commercial systems who discover open source AID through community support, advocacy, and social channels
- PwD who are learning Trio with support from experienced users or healthcare professionals

### Direction

Over time, Trio aims to work safely for **any** person with diabetes who is willing to learn, while continuing to bring along the experienced users, "super users", and contributors who help shape and improve the project and the OS-AID ecosystem as a whole.

---

## To download this repo:

You can either use the Build Script or you can run each command manually.

### Build Script:

If you copy, paste, and run the following script in Terminal, it will guide you through downloading and installing Trio. More information about the script can be found [here](https://triodocs.org/install/build/mac/build/).

```
/bin/bash -c "$(curl -fsSL \
  https://raw.githubusercontent.com/loopandlearn/lnl-scripts/main/TrioBuildSelectScript.sh)"
```

### Command Line Interface (CLI):

In Terminal, `cd` to the folder where you want your download to reside, change `<branch>` in the command below to the branch you want to download (ie. `dev`), and press `return`.

```
git clone --branch=<branch> --recurse-submodules https://github.com/nightscout/Trio.git && cd Trio
```

Create a ConfigOverride.xcconfig file that contains your Apple Developer ID (something like `123A4BCDE5`). This will automate signing of the build targets in Xcode:

Copy the command below, and replace `xxxxxxxxxx` by your Apple Developer ID before running the command in Terminal.

```
echo 'DEVELOPER_TEAM = xxxxxxxxxx' > ConfigOverride.xcconfig
```

Then launch Xcode and build the Trio app:

```
xed .
```

---

## To build directly in GitHub, without using Xcode:

**Instructions**:

- For **`main`** branch:  
   https://github.com/nightscout/Trio/blob/main/fastlane/testflight.md
- For **`dev`** branch:
  https://github.com/nightscout/Trio/blob/dev/fastlane/testflight.md

Instructions in **greater detail**:

- https://triodocs.org/install/build/browser/browser-build-overview/

---

## Please understand that Trio is:

Trio is not an approved medical device. It has not been cleared or approved by the FDA, carries no CE mark, and has not been reviewed by any other regulator.

Trio is shared as source code that you build and run yourself. The choice to use it, and the risk and liability that come with it, are yours.

- **Insulin needs care.** Wrong settings, hardware problems, lost connections, or software bugs can lead to too much or too little insulin. That can cause severe lows or diabetic ketoacidosis (DKA), and can be life-threatening. Always keep a way to check your glucose and give insulin manually, and know how to go back to manual therapy.
- **Not medical advice.** Talk with your diabetes care team before changing therapy settings, and keep them in the loop.
- **No warranty.** Trio is provided "as is", and the people who build it are not liable for harm arising from its use. See the AGPL-3.0 license for details.

### No affiliation or endorsement

Trio works with pumps, CGMs, and services through open source drivers written by the community. It is not affiliated with or endorsed by the companies behind those devices and services, including Dexcom, Medtronic (MiniMed), Insulet (Omnipod), Abbott (FreeStyle Libre), Roche (Accu-Chek), Senseonics (Eversense), SOOIL (Dana), Medtrum (Nano), Syai, Tandem (Mobi), Garmin, Apple, Tidepool, and the makers of RileyLink, OrangeLink, MiaoMiao, and Bubble devices. Their names and trademarks belong to them and are used here only to say which hardware a driver supports. Using Trio may void a device's warranty, and these companies cannot help with Trio questions.

## Documentation

- [Trio documentation](https://triodocs.org/)
- [OpenAPS documentation](https://openaps.readthedocs.io/en/latest/)
- [Crowdin](https://crowdin.triodocs.org/) is the collaborative platform we are using to manage the **translation** and localization of the Trio App.
- [Loop lokalise](https://loopkit.github.io/loopdocs/faqs/app-translation/#code-translation) is the collaborative platform used to manage the translations and localizations from shared pump managers, CGM managers, and services.

## Support

- [Trio Facebook Group](https://facebook.triodocs.org/)
- [Loop and Learn Facebook Group](https://m.facebook.com/groups/LOOPandLEARN/)
- [Looped Facebook Group](https://m.facebook.com/groups/TheLoopedGroup/)

For questions or contributions, please join our [Discord server](https://discord.triodocs.org).

## License

Trio is licensed under the **GNU Affero General Public License v3.0 or later (AGPL-3.0-or-later)**. The full text is in [`LICENSE.txt`](LICENSE.txt). Copyright, the retained MIT notice from Trio's FreeAPS X heritage, and third-party terms are in [`NOTICE.md`](NOTICE.md).

In short, and without replacing the license itself:

- You may use, study, modify, and share Trio.
- If you distribute Trio or a modified version, you must release your source under the same license and keep the copyright and license notices intact.
- If you run a modified version as a network service that other people interact with, AGPL section 13 requires you to offer those users the corresponding source of your version.
- There is no warranty. See [Please understand that Trio is](#please-understand-that-trio-is).

Releases published before this license change remain available under the MIT license; everything from this point on is AGPL-3.0-or-later.

The pump drivers, CGM drivers, service integrations, and algorithm packages that Trio builds against are separate projects included as git submodules, each under its own license (mostly MIT, BSD 2-Clause for TidepoolService). They are not covered by Trio's license. Bundled alarm sounds and voice alerts are covered by [`ACKNOWLEDGEMENTS.md`](ACKNOWLEDGEMENTS.md).
