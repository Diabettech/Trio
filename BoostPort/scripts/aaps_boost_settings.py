"""Print the AAPS Boost settings table that TrioTests/BoostSettingsAapsTests.swift checks Trio against.

Reads every ApsBoost key's default and range from core/keys at an AAPS Boost tag and prints the Swift
rows for the test, mapped to the Trio field that holds the same setting. Run it at every AAPS sync and
paste its output over the table in the test; the test then fails wherever Trio's default or load clamp
differs from AAPS. A numeric or on/off AAPS Boost key that is neither mapped nor listed in NOT_PORTED is
reported on stderr with exit status 1, so such a setting AAPS adds cannot pass unnoticed; String keys
(HH:mm times and stored state) are listed in a comment for checking by hand.

    python3 BoostPort/scripts/aaps_boost_settings.py ~/StudioProjects/Boost-v1-parity-aaps-644 4.0.0-boost-6.4.4
"""
import re
import subprocess
import sys

# Trio field -> AAPS key, for every Boost setting Trio has.
MAPPED = {
    "boostDynIsfNormalTarget": "ApsBoostDynIsfNormalTarget",
    "boostBolus": "ApsBoostBolus",
    "boostMaxIOB": "ApsBoostMaxIob",
    "boostInsulinReqPct": "ApsBoostInsulinReqPct",
    "boostScale": "ApsBoostScale",
    "boostPercentScale": "ApsBoostPercentScale",
    "boostEnablePercentScale": "ApsBoostEnablePercentScale",
    "boostAllowWithHighTt": "ApsBoostAllowWithHighTt",
    "boostV5Aggression": "ApsBoostV5Aggression",
    "boostV5HypoCaution": "ApsBoostV5HypoCaution",
    "boostV5Sensitivity": "ApsBoostV5Sensitivity",
    "boostV5ConfirmedCapU": "ApsBoostV5ConfirmedCapU",
    "boostV5CommittedCapU": "ApsBoostV5CommittedCapU",
    "boostCumulativeSmbCap60Min": "ApsBoostCumulativeSmbCap60Min",
    "boostV5FastCarbConfirm": "ApsBoostV5FastCarbConfirm",
    "boostV5ComposedFloorActive": "ApsBoostV5ComposedFloorActive",
    "boostV5AggressiveEarlyConfirm": "ApsBoostV5AggressiveEarlyConfirm",
    "boostV5VelocityBudgetActive": "ApsBoostV5VelocityBudgetActive",
    "boostV5PrimerCapU": "ApsBoostV5PrimerCapU",
    "boostV5PrimerTbrFallback": "ApsBoostV5PrimerTbrFallback",
    "boostV5PrimerBolusMode": "ApsBoostV5PrimerBolusMode",
    "boostV5ConfirmTranche": "ApsBoostV5ConfirmTranche",
    "boostV5TrancheFraction": "ApsBoostV5TrancheFraction",
    "boostV5TrancheThreshold": "ApsBoostV5TrancheThreshold",
    "boostNightModeEnabled": "ApsBoostNightModeEnabled",
    "boostNightModeBgOffset": "ApsBoostNightModeBgOffset",
    "boostNightModeDisableWithCob": "ApsBoostNightModeDisableWithCob",
    "boostNightModeDisableWithLowTt": "ApsBoostNightModeDisableWithLowTt",
    "boostNightModeAutoBySleep": "ApsBoostNightModeAutoBySleep",
    "boostSleepInHours": "ApsBoostSleepInHours",
    "boostSleepInSteps": "ApsBoostSleepInSteps",
    "boostV6PreMealEnabled": "ApsBoostV6PreMealTarget",
    "boostV6PreMealTargetMgdl": "ApsBoostV6PreMealTargetMgdl",
    "boostV6PreMealLeadMin": "ApsBoostV6PreMealLeadMin",
    "boostActivitySteps5": "ApsBoostActivitySteps5",
    "boostActivitySteps15": "ApsBoostActivitySteps15",
    "boostActivitySteps30": "ApsBoostActivitySteps30",
    "boostActivitySteps60": "ApsBoostActivitySteps60",
    "boostActivityPct": "ApsBoostActivityPct",
    "boostInactivitySteps": "ApsBoostInactivitySteps",
    "boostInactivityPct": "ApsBoostInactivityPct",
    "boostHrIntegrationEnabled": "ApsBoostHrIntegrationEnabled",
    "boostHrMaxBpm": "ApsBoostHrMaxBpm",
    "boostHrRestingBpm": "ApsBoostHrRestingBpm",
    "boostHrStressDetection": "ApsBoostHrStressDetection",
    "boostPostExerciseEnabled": "ApsBoostPostExerciseRecoveryEnabled",
    "boostPostExerciseHours": "ApsBoostPostExerciseRecoveryHours",
    "boostPostExerciseTarget": "ApsBoostPostExerciseRecoveryTarget",
    "boostPostExerciseScale": "ApsBoostPostExerciseRecoveryScale",
    "boostPostExerciseMinDuration": "ApsBoostPostExerciseMinDuration",
}

# AAPS Boost keys Trio has no field for, each with the reason, as BOOST.md states them.
NOT_PORTED = {
    "ApsBoostNightModeStart": "Trio holds whole hours (boostNightModeStartHour, 0-23)",
    "ApsBoostNightModeEnd": "Trio holds whole hours (boostNightModeEndHour, 0-23)",
    "ApsBoostV5ActiveDosing": "replaced by boostMode",
    "ApsBoostUseTdd": "TDD-based ISF removed 8 December 2026",
    "ApsBoostAdjustSensitivity": "TDD-based ISF removed 8 December 2026",
    "ApsBoostAutosensWhenNoTdd": "TDD-based ISF removed 8 December 2026",
    "ApsBoostDynIsfVelocity": "TDD-based ISF removed 8 December 2026",
    "ApsBoostDynIsfBgCap": "TDD-based ISF removed 8 December 2026",
    "ApsBoostDynIsfAdjustmentFactor": "TDD-based ISF removed 8 December 2026",
    "ApsBoostHrWindowMinutes": "fixed at the AAPS default",
    "ApsBoostPreSleepLeadMin": "fixed at the AAPS default",
    "ApsBoostSleepHysteresisMin": "fixed at the AAPS default",
    "ApsBoostWakeHrHysteresisMin": "fixed at the AAPS default",
    "ApsBoostHealthConnectHrEnabled": "Android only",
    "ApsBoostHealthConnectPollMin": "Android only",
    "ApsBoostActivityShadowEnabled": "activity-load shadow not wired in Trio",
    "ApsBoostAllowAllBgSources": "Android only",
    "ApsBoostBypassVersionCheck": "Android only",
    "ApsBoostV2ChartFaithful": "chart only",
    "ApsBoostStartTime": "retired in AAPS",
    "ApsBoostEndTime": "retired in AAPS",
    "ApsBoostV5AutoConfigDone": "state, boostV5AutoConfigDone",
}

KEY_FILES = ["BooleanKey.kt", "DoubleKey.kt", "IntKey.kt", "UnitDoubleKey.kt", "StringKey.kt", "LongKey.kt"]
NUM = r"(-?[0-9.]+)L?"


def keys(repo, ref):
    out = {}
    for name in KEY_FILES:
        path = f"core/keys/src/commonMain/kotlin/app/aaps/core/keys/{name}"
        src = subprocess.run(["git", "-C", repo, "show", f"{ref}:{path}"], capture_output=True, text=True, check=False)
        if src.returncode:
            continue
        for line in src.stdout.splitlines():
            m = re.match(r"\s+(ApsBoost\w+)\((.*)", line)
            if not m:
                continue
            key, rest = m.groups()
            if "exportable = false" in rest:
                continue  # internal state, not a setting
            if name == "BooleanKey.kt":
                b = re.match(r'"[^"]*",\s*(true|false)', rest)
                out[key] = ("bool", b.group(1)) if b else None
                continue
            d = re.search(r"defaultValue\s*=\s*" + NUM, rest)
            lo = re.search(r"\bmin(?:Mgdl)?\s*=\s*" + NUM, rest)
            hi = re.search(r"\bmax(?:Mgdl)?\s*=\s*" + NUM, rest)
            out[key] = ("num", d.group(1), lo.group(1), hi.group(1)) if d and lo and hi else ("other",)
    return out


def main():
    repo, ref = sys.argv[1], sys.argv[2]
    found = keys(repo, ref)
    if not found:
        sys.exit(f"no ApsBoost keys read from {repo} at {ref}")
    print(f"    // AAPS {ref}, from BoostPort/scripts/aaps_boost_settings.py")
    print("    static let numeric: [(field: String, aaps: String, def: Decimal, min: Decimal, max: Decimal)] = [")
    for field, key in MAPPED.items():
        k = found.get(key)
        if k and k[0] == "num":
            print(f'        ("{field}", "{key}", {k[1]}, {k[2]}, {k[3]}),')
    print("    ]")
    print("    static let switches: [(field: String, aaps: String, def: Bool)] = [")
    for field, key in MAPPED.items():
        k = found.get(key)
        if k and k[0] == "bool":
            print(f'        ("{field}", "{key}", {k[1]}),')
    print("    ]")
    problems = [f"mapped but not found in AAPS: {key}" for key in MAPPED.values() if key not in found]
    problems += [f"neither mapped nor in NOT_PORTED: {key}" for key, v in found.items()
                 if key not in MAPPED.values() and key not in NOT_PORTED and v != ("other",)]
    # String keys (times such as HH:mm, and stored state) are not parsed; list them for a reader to check.
    others = sorted(k for k, v in found.items() if v == ("other",) and k not in NOT_PORTED and k not in MAPPED.values())
    print("    // String keys not parsed, for checking by hand: " + ", ".join(others))
    for p in problems:
        print(p, file=sys.stderr)
    sys.exit(1 if problems else 0)


if __name__ == "__main__":
    main()
