# Glucose smoothing (`GlucoseSmoothingCore`)

Two CGM smoothers for Trio, selected under Settings › CGM when Smooth Glucose Value is on:

- Exponential (default): Trio's double-exponential smoother, ported from AndroidAPS
  `ExponentialSmoothingPlugin`. Moved here from `FetchGlucoseManager` unchanged in arithmetic.
- Adaptive (UKF): an unscented Kalman filter over glucose and its rate of change, with measurement
  noise learned from the sensor's own residuals, Huber-style down-weighting of outliers, process-noise
  inflation when a 2-of-3 gate sees a real trend, and a Rauch–Tung–Striebel backward pass that
  revises past points (the newest point, which dosing uses, is causal).

Both run every cycle. The selected one writes `smoothedGlucose`, which oref doses from; both values,
the UKF's learned noise and any learning reset are logged at debug under the CGM category.

## Gaps and close readings

Before the UKF runs, `GlucoseBucketing.recentWindow` keeps only readings after the newest gap of
12 minutes or more, counted as the exponential smoother counts it, and averages readings 2 minutes
or less apart. Gaps are never filled. While fewer than 4 readings follow a gap, the raw value
(floored at 39) is stored, as the exponential smoother does. This differs from AndroidAPS, which
interpolates across every gap before any smoother runs.

## Provenance

`UnscentedKalmanFilter` ports AndroidAPS `UnscentedKalmanFilterPlugin.kt` (original by piecycle,
May 2026, with refactors by Milos Kozak) in the adaptive revision by Tim Street from Boost-AAPS-core, without its
IOB-gated compression-low guard. It matches a Python reference implementation to 1e-6
(`UkfPythonParityTests`) and the Kotlin unit test's golden vectors (`UkfGoldenVectorTests`).

## Use

```swift
let engine = UnscentedKalmanFilter(sensorChangedSinceLastCall: { sensorSwapped })
let smoothed = engine.smooth(GlucoseBucketing.recentWindow(readings)) // readings newest-first
```

`smooth()` needs newest-first input; fed oldest-first it forms no segment and returns raw.
`UkfOrderingRegressionTest` guards the reversal in `FetchGlucoseManager`.

## Test

```
cd GlucoseSmoothing && swift test
```

## Scope

A sensing change: an estimate of the glucose signal and its rate. No dosing or glycaemic outcome is
claimed from retrospective data.
