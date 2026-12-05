"""Reference implementation of the Bench Judge statistic in plain Python.

The GDScript port lives in ``addons/bench_judge/core/bench_stats.gd``. Both
must give the same numbers: the expected values in ``tests/run_tests.gd`` are
produced by this file (``python -I tests/reference/stats_ref.py``) and this
file is itself checked against textbook values in ``tests/test_stats_ref.py``.

Rules (lower is better, values are milliseconds per frame):

* fewer than ``min_runs`` runs on either side   -> NEED MORE RUNS
* Welch p < alpha and |B - A| >= noise          -> FASTER / SLOWER
* Welch p < alpha but |B - A| < noise           -> NEUTRAL (below run-to-run noise)
* alpha <= p < trend_alpha                      -> NEED MORE RUNS (a trend, not proven)
* otherwise                                     -> NEUTRAL

``noise`` is the sample standard deviation of A's run values: how much two
runs of the *same* build differ.
"""

from __future__ import annotations

import math
from collections.abc import Sequence

FASTER = "FASTER"
SLOWER = "SLOWER"
NEUTRAL = "NEUTRAL"
NEED_MORE = "NEED MORE RUNS"

_LANCZOS_G = 7.0
_LANCZOS = (
    0.99999999999980993,
    676.5203681218851,
    -1259.1392167224028,
    771.32342877765313,
    -176.61502916214059,
    12.507343278686905,
    -0.13857109526572012,
    9.9843695780195716e-6,
    1.5056327351493116e-7,
)


def log_gamma(x: float) -> float:
    """ln(Gamma(x)) for x > 0 (Lanczos approximation, reflection below 0.5)."""
    if x < 0.5:
        return math.log(math.pi / abs(math.sin(math.pi * x))) - log_gamma(1.0 - x)
    x -= 1.0
    series = _LANCZOS[0]
    for i in range(1, len(_LANCZOS)):
        series += _LANCZOS[i] / (x + i)
    t = x + _LANCZOS_G + 0.5
    return 0.5 * math.log(2.0 * math.pi) + (x + 0.5) * math.log(t) - t + math.log(series)


def _beta_fraction(a: float, b: float, x: float) -> float:
    """Continued fraction for the incomplete beta function (modified Lentz)."""
    tiny = 1e-300
    c = 1.0
    d = 1.0 - (a + b) * x / (a + 1.0)
    d = 1.0 / (d if abs(d) > tiny else tiny)
    result = d
    for m in range(1, 301):
        # even step
        num = m * (b - m) * x / ((a + 2 * m - 1.0) * (a + 2 * m))
        d = 1.0 + num * d
        d = 1.0 / (d if abs(d) > tiny else tiny)
        c = 1.0 + num / c
        c = c if abs(c) > tiny else tiny
        result *= d * c
        # odd step
        num = -(a + m) * (a + b + m) * x / ((a + 2 * m) * (a + 2 * m + 1.0))
        d = 1.0 + num * d
        d = 1.0 / (d if abs(d) > tiny else tiny)
        c = 1.0 + num / c
        c = c if abs(c) > tiny else tiny
        step = d * c
        result *= step
        if abs(step - 1.0) < 1e-14:
            break
    return result


def reg_inc_beta(a: float, b: float, x: float) -> float:
    """Regularised incomplete beta I_x(a, b)."""
    if x <= 0.0:
        return 0.0
    if x >= 1.0:
        return 1.0
    ln_front = log_gamma(a + b) - log_gamma(a) - log_gamma(b) + a * math.log(x) + b * math.log(1.0 - x)
    front = math.exp(ln_front)
    if x < (a + 1.0) / (a + b + 2.0):
        return front * _beta_fraction(a, b, x) / a
    return 1.0 - front * _beta_fraction(b, a, 1.0 - x) / b


def t_two_sided_p(t: float, df: float) -> float:
    """Two-sided p-value of Student's t with ``df`` degrees of freedom."""
    if math.isinf(t):
        return 0.0
    if df <= 0.0:
        return 1.0
    return reg_inc_beta(df / 2.0, 0.5, df / (df + t * t))


def mean(values: Sequence[float]) -> float:
    return sum(values) / len(values) if values else 0.0


def variance(values: Sequence[float]) -> float:
    n = len(values)
    if n < 2:
        return 0.0
    m = mean(values)
    return sum((v - m) ** 2 for v in values) / (n - 1)


def sd(values: Sequence[float]) -> float:
    return math.sqrt(variance(values))


def percentile(values: Sequence[float], p: float) -> float:
    """Linear interpolation between closest ranks (numpy's default)."""
    if not values:
        return 0.0
    s = sorted(values)
    pos = max(0.0, min(100.0, p)) / 100.0 * (len(s) - 1)
    lo = math.floor(pos)
    hi = math.ceil(pos)
    return s[lo] + (s[hi] - s[lo]) * (pos - lo)


def welch(a: Sequence[float], b: Sequence[float]) -> dict:
    na, nb = len(a), len(b)
    delta = mean(b) - mean(a)
    if na < 2 or nb < 2:
        return {"t": 0.0, "df": 0.0, "p": 1.0, "se": 0.0}
    va = variance(a) / na
    vb = variance(b) / nb
    se = math.sqrt(va + vb)
    if se == 0.0:
        if delta == 0.0:
            return {"t": 0.0, "df": float(na + nb - 2), "p": 1.0, "se": 0.0}
        return {"t": math.copysign(math.inf, delta), "df": float(na + nb - 2), "p": 0.0, "se": 0.0}
    df = (va + vb) ** 2 / (va * va / (na - 1) + vb * vb / (nb - 1))
    t = delta / se
    return {"t": t, "df": df, "p": t_two_sided_p(t, df), "se": se}


def judge(
    a: Sequence[float],
    b: Sequence[float],
    min_runs: int = 4,
    alpha: float = 0.05,
    trend_alpha: float = 0.2,
) -> dict:
    ma, mb = mean(a), mean(b)
    delta = mb - ma
    noise = sd(a)
    w = welch(a, b)
    pairs = min(len(a), len(b))
    res = {
        "n_a": len(a),
        "n_b": len(b),
        "mean_a": ma,
        "mean_b": mb,
        "delta_ms": delta,
        "delta_pct": 100.0 * delta / ma if ma else 0.0,
        "noise_ms": noise,
        "t": w["t"],
        "df": w["df"],
        "p": w["p"],
        "pairs": pairs,
        "wins_b": sum(1 for i in range(pairs) if b[i] < a[i]),
    }
    if len(a) < min_runs or len(b) < min_runs:
        res["verdict"] = NEED_MORE
    elif w["p"] < alpha and abs(delta) >= noise:
        res["verdict"] = FASTER if delta < 0 else SLOWER
    elif w["p"] < alpha:
        res["verdict"] = NEUTRAL
    elif w["p"] < trend_alpha:
        res["verdict"] = NEED_MORE
    else:
        res["verdict"] = NEUTRAL
    return res


def windows_over_budget(frame_ms: Sequence[float], window_s: float = 5.0, budgets: Sequence[float] = (33.3, 16.7)) -> dict:
    """Split the frame times into consecutive windows of ``window_s`` seconds.

    A window's value is its mean frame time (elapsed ms / frames). A trailing
    partial window is dropped unless it is the only one.
    """
    limit = window_s * 1000.0
    windows: list[float] = []
    acc = 0.0
    count = 0
    for ms in frame_ms:
        acc += ms
        count += 1
        if acc >= limit:
            windows.append(acc / count)
            acc = 0.0
            count = 0
    if not windows and count:
        windows.append(acc / count)
    over = {}
    over_count = {}
    for budget in budgets:
        key = f"{budget:.1f}"
        n_over = sum(1 for w in windows if w > budget)
        over_count[key] = n_over
        over[key] = n_over / len(windows) if windows else 0.0
    return {
        "window_s": window_s,
        "windows": len(windows),
        "worst_ms": max(windows) if windows else 0.0,
        "over": over,
        "over_count": over_count,
    }


def summarize(frame_ms: Sequence[float]) -> dict:
    m = mean(frame_ms)
    p99 = percentile(frame_ms, 99.0)
    return {
        "frames": len(frame_ms),
        "mean_ms": m,
        "median_ms": percentile(frame_ms, 50.0),
        "p95_ms": percentile(frame_ms, 95.0),
        "p99_ms": p99,
        "max_ms": max(frame_ms) if frame_ms else 0.0,
        "sd_ms": sd(frame_ms),
        "fps": 1000.0 / m if m else 0.0,
        "low1_fps": 1000.0 / p99 if p99 else 0.0,
    }


# Fixed data sets shared with tests/run_tests.gd.
CASES = {
    "faster": ([44.1, 45.2, 43.8, 44.9, 45.6, 44.3], [42.0, 42.9, 41.7, 42.5, 43.1, 42.2]),
    "neutral": ([44.1, 45.2, 43.8, 44.9], [44.0, 45.0, 44.2, 45.1]),
    "few": ([44.1, 45.2, 43.8], [42.0, 42.9, 41.7]),
    "trend": ([10.0, 12.0, 11.0, 13.0], [9.5, 10.5, 10.0, 11.0]),
    "below_noise": ([10.0, 12.2] * 6, [9.0, 11.2] * 6),
    "slower": ([20.0, 20.4, 19.8, 20.2], [22.1, 22.6, 21.9, 22.3]),
}
WINDOW_FRAMES = [16.0] * 400 + [40.0] * 300 + [20.0] * 10


def _golden() -> None:
    for name, (a, b) in CASES.items():
        r = judge(a, b)
        print(f"{name}: verdict={r['verdict']} delta={r['delta_ms']:.9f} noise={r['noise_ms']:.9f} "
              f"t={r['t']:.9f} df={r['df']:.9f} p={r['p']:.9f} wins={r['wins_b']}/{r['pairs']}")
    print("windows:", windows_over_budget(WINDOW_FRAMES))
    print("summary:", summarize([10.0, 20.0, 30.0, 40.0, 50.0]))
    for t, df in ((2.776445105, 4.0), (2.228138852, 10.0), (12.70620474, 1.0), (1.5, 7.3)):
        print(f"p(t={t}, df={df}) = {t_two_sided_p(t, df):.12f}")


if __name__ == "__main__":
    _golden()
