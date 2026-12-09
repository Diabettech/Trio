"""Expected values for ExponentialSmootherTests, transcribed from upstream nightscout/Trio dev
FetchGlucoseManager.applyExponentialSmoothingAndStore (minimumWindowSize 4, gap 12 min, weights
0.4/0.5/0.4/1.0, round half away from zero, floor 39). Run: python3 exponential_reference.py"""
from decimal import ROUND_HALF_UP
from decimal import Decimal as D


def smooth(values, minutes):
    n = len(values)
    valid = max(n - 1, 0)
    for off in range(n - 1):
        newer, older = n - 1 - off, n - 2 - off
        if round(minutes[newer] - minutes[older]) >= 12:
            valid = off + 1
            break
        if values[newer] == 38:
            valid = off
            break
    out = [None] * n
    start = n - valid
    if valid < 4:
        for i in range(start, n):
            out[i] = max(D(values[i]), D(39))
        return out
    w = values[start:]
    f = [D(w[0])]
    for r in w[1:]:
        f.append(f[-1] + D('0.5') * (D(r) - f[-1]))
    s, d = D(w[0]), D(w[1] - w[0])
    so = [s]
    for r in w[1:]:
        ns = D('0.4') * D(r) + (1 - D('0.4')) * (s + d)
        d = D(1) * (ns - s) + 0 * d
        s = ns
        so.append(ns)
    for k, (a, b) in enumerate(zip(f, so)):
        out[start + k] = max((D('0.4') * a + D('0.6') * b).quantize(D(1), rounding=ROUND_HALF_UP), D(39))
    return out


if __name__ == "__main__":
    print(smooth([100, 104, 111, 109, 118, 125, 121, 130, 138, 135], [5 * i for i in range(10)]))
    print(smooth([100, 105, 110, 115, 120, 200, 205, 210], [0, 5, 10, 15, 20, 35, 40, 45]))
    print(smooth([60, 52, 45, 41, 38, 37, 40], [5 * i for i in range(7)]))
