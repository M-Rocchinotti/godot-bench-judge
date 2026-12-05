@tool
extends RefCounted
## Statistics for Bench Judge: descriptive numbers, Welch's t-test, the
## A/B verdict and "windows over budget".
##
## All functions are static. Values are milliseconds per frame or per run,
## so lower is better. The same rules are implemented in Python in
## tests/reference/stats_ref.py, which produces the expected numbers that
## tests/run_tests.gd checks.
##
## Usage:
##     const Stats = preload("res://addons/bench_judge/core/bench_stats.gd")
##     var result: Dictionary = Stats.judge(a_means, b_means)

const FASTER := "FASTER"
const SLOWER := "SLOWER"
const NEUTRAL := "NEUTRAL"
const NEED_MORE := "NEED MORE RUNS"

const DEFAULT_MIN_RUNS := 4
const DEFAULT_ALPHA := 0.05
const DEFAULT_TREND_ALPHA := 0.2
const DEFAULT_WINDOW_S := 5.0
const DEFAULT_BUDGETS_MS := [33.3, 16.7]

const _LANCZOS_G := 7.0
const _LANCZOS = [
	0.99999999999980993,
	676.5203681218851,
	-1259.1392167224028,
	771.32342877765313,
	-176.61502916214059,
	12.507343278686905,
	-0.13857109526572012,
	9.9843695780195716e-6,
	1.5056327351493116e-7,
]
const _TINY := 1e-300


# --- descriptive -----------------------------------------------------------

static func mean(values: PackedFloat64Array) -> float:
	if values.is_empty():
		return 0.0
	var total: float = 0.0
	for v in values:
		total += v
	return total / values.size()


## Sample variance (divides by n - 1). 0 for fewer than two values.
static func variance(values: PackedFloat64Array) -> float:
	var n: int = values.size()
	if n < 2:
		return 0.0
	var m: float = mean(values)
	var acc: float = 0.0
	for v in values:
		acc += (v - m) * (v - m)
	return acc / (n - 1)


static func sd(values: PackedFloat64Array) -> float:
	return sqrt(variance(values))


## Percentile with linear interpolation between closest ranks (numpy default).
## p is 0..100. The input is not modified.
static func percentile(values: PackedFloat64Array, p: float) -> float:
	if values.is_empty():
		return 0.0
	var sorted_values: PackedFloat64Array = values.duplicate()
	sorted_values.sort()
	var pos: float = clampf(p, 0.0, 100.0) / 100.0 * (sorted_values.size() - 1)
	var lo: int = floori(pos)
	var hi: int = ceili(pos)
	return sorted_values[lo] + (sorted_values[hi] - sorted_values[lo]) * (pos - lo)


static func max_value(values: PackedFloat64Array) -> float:
	if values.is_empty():
		return 0.0
	var best: float = values[0]
	for v in values:
		best = maxf(best, v)
	return best


## Frame-time summary of one run.
static func summarize(frame_ms: PackedFloat64Array) -> Dictionary:
	var m: float = mean(frame_ms)
	var p99: float = percentile(frame_ms, 99.0)
	return {
		"frames": frame_ms.size(),
		"mean_ms": m,
		"median_ms": percentile(frame_ms, 50.0),
		"p95_ms": percentile(frame_ms, 95.0),
		"p99_ms": p99,
		"max_ms": max_value(frame_ms),
		"sd_ms": sd(frame_ms),
		"fps": 1000.0 / m if m > 0.0 else 0.0,
		"low1_fps": 1000.0 / p99 if p99 > 0.0 else 0.0,
	}


# --- special functions -----------------------------------------------------

## ln(Gamma(x)) for x > 0 (Lanczos approximation, reflection below 0.5).
static func log_gamma(x: float) -> float:
	if x < 0.5:
		return log(PI / absf(sin(PI * x))) - log_gamma(1.0 - x)
	var z: float = x - 1.0
	var series: float = _LANCZOS[0]
	for i in range(1, _LANCZOS.size()):
		series += _LANCZOS[i] / (z + i)
	var t: float = z + _LANCZOS_G + 0.5
	return 0.5 * log(2.0 * PI) + (z + 0.5) * log(t) - t + log(series)


static func _not_tiny(v: float) -> float:
	return v if absf(v) > _TINY else _TINY


## Continued fraction for the incomplete beta function (modified Lentz).
static func _beta_fraction(a: float, b: float, x: float) -> float:
	var c: float = 1.0
	var d: float = 1.0 / _not_tiny(1.0 - (a + b) * x / (a + 1.0))
	var result: float = d
	for m in range(1, 301):
		var num: float = m * (b - m) * x / ((a + 2.0 * m - 1.0) * (a + 2.0 * m))
		d = 1.0 / _not_tiny(1.0 + num * d)
		c = _not_tiny(1.0 + num / c)
		result *= d * c
		num = -(a + m) * (a + b + m) * x / ((a + 2.0 * m) * (a + 2.0 * m + 1.0))
		d = 1.0 / _not_tiny(1.0 + num * d)
		c = _not_tiny(1.0 + num / c)
		var step: float = d * c
		result *= step
		if absf(step - 1.0) < 1e-14:
			break
	return result


## Regularised incomplete beta I_x(a, b).
static func reg_inc_beta(a: float, b: float, x: float) -> float:
	if x <= 0.0:
		return 0.0
	if x >= 1.0:
		return 1.0
	var ln_front: float = log_gamma(a + b) - log_gamma(a) - log_gamma(b) + a * log(x) + b * log(1.0 - x)
	var front: float = exp(ln_front)
	if x < (a + 1.0) / (a + b + 2.0):
		return front * _beta_fraction(a, b, x) / a
	return 1.0 - front * _beta_fraction(b, a, 1.0 - x) / b


## Two-sided p-value of Student's t with df degrees of freedom.
static func t_two_sided_p(t: float, df: float) -> float:
	if is_inf(t):
		return 0.0
	if df <= 0.0:
		return 1.0
	return reg_inc_beta(df / 2.0, 0.5, df / (df + t * t))


# --- comparison ------------------------------------------------------------

## Welch's unequal-variance t-test of B against A.
## Returns {"t", "df", "p", "se"}; t < 0 means B is lower (faster).
static func welch(a: PackedFloat64Array, b: PackedFloat64Array) -> Dictionary:
	var na: int = a.size()
	var nb: int = b.size()
	var delta: float = mean(b) - mean(a)
	if na < 2 or nb < 2:
		return {"t": 0.0, "df": 0.0, "p": 1.0, "se": 0.0}
	var va: float = variance(a) / na
	var vb: float = variance(b) / nb
	var se: float = sqrt(va + vb)
	if se == 0.0:
		if delta == 0.0:
			return {"t": 0.0, "df": float(na + nb - 2), "p": 1.0, "se": 0.0}
		return {"t": INF if delta > 0.0 else -INF, "df": float(na + nb - 2), "p": 0.0, "se": 0.0}
	var df: float = (va + vb) * (va + vb) / (va * va / (na - 1) + vb * vb / (nb - 1))
	var t: float = delta / se
	return {"t": t, "df": df, "p": t_two_sided_p(t, df), "se": se}


## The A/B verdict. a and b hold one value per run (normally the run's mean
## frame time after warmup). Options: "min_runs" (4), "alpha" (0.05),
## "trend_alpha" (0.2).
##
## Rules:
##   fewer than min_runs on a side           -> NEED MORE RUNS
##   p < alpha and |B - A| >= A's noise      -> FASTER / SLOWER
##   p < alpha but |B - A| <  A's noise      -> NEUTRAL (below run-to-run noise)
##   alpha <= p < trend_alpha                -> NEED MORE RUNS (trend, not proven)
##   otherwise                               -> NEUTRAL
## A's noise is the sample standard deviation of A's run values.
static func judge(a: PackedFloat64Array, b: PackedFloat64Array, options: Dictionary = {}) -> Dictionary:
	var min_runs: int = int(options.get("min_runs", DEFAULT_MIN_RUNS))
	var alpha: float = float(options.get("alpha", DEFAULT_ALPHA))
	var trend_alpha: float = float(options.get("trend_alpha", DEFAULT_TREND_ALPHA))
	var ma: float = mean(a)
	var mb: float = mean(b)
	var delta: float = mb - ma
	var noise: float = sd(a)
	var w: Dictionary = welch(a, b)
	var p: float = w["p"]
	var pairs: int = mini(a.size(), b.size())
	var wins: int = 0
	for i in range(pairs):
		if b[i] < a[i]:
			wins += 1
	var result := {
		"n_a": a.size(),
		"n_b": b.size(),
		"mean_a": ma,
		"mean_b": mb,
		"delta_ms": delta,
		"delta_pct": 100.0 * delta / ma if ma != 0.0 else 0.0,
		"noise_ms": noise,
		"t": w["t"],
		"df": w["df"],
		"p": p,
		"pairs": pairs,
		"wins_b": wins,
		"min_runs": min_runs,
		"alpha": alpha,
	}
	var verdict: String = NEUTRAL
	var reason: String = ""
	if a.size() < min_runs or b.size() < min_runs:
		verdict = NEED_MORE
		reason = "Need at least %d runs per side (A has %d, B has %d)." % [min_runs, a.size(), b.size()]
	elif p < alpha and absf(delta) >= noise:
		verdict = FASTER if delta < 0.0 else SLOWER
		reason = "B is %.2f ms (%.1f %%) %s than A, p = %.4f, more than A's run-to-run noise of %.2f ms." % [
			absf(delta), absf(result["delta_pct"]), "faster" if delta < 0.0 else "slower", p, noise]
	elif p < alpha:
		reason = "The difference of %.2f ms is significant (p = %.4f) but smaller than A's run-to-run noise of %.2f ms." % [
			absf(delta), p, noise]
	elif p < trend_alpha:
		verdict = NEED_MORE
		reason = "There is a trend of %+.3f ms (p = %.3f) but it is not proven. Add runs to both sides." % [delta, p]
	else:
		reason = "No difference beyond noise (%+.3f ms, p = %.3f)." % [delta, p]
	result["verdict"] = verdict
	result["reason"] = reason
	return result


## Splits frame times into consecutive windows of window_s seconds and
## reports the share of windows whose mean frame time is over each budget.
## A trailing partial window is dropped unless it is the only one.
## Budget keys are formatted with one decimal ("33.3").
static func windows_over_budget(frame_ms: PackedFloat64Array, window_s: float = DEFAULT_WINDOW_S, budgets: Array = DEFAULT_BUDGETS_MS) -> Dictionary:
	var limit: float = window_s * 1000.0
	var windows := PackedFloat64Array()
	var acc: float = 0.0
	var count: int = 0
	for ms in frame_ms:
		acc += ms
		count += 1
		if acc >= limit:
			windows.append(acc / count)
			acc = 0.0
			count = 0
	if windows.is_empty() and count > 0:
		windows.append(acc / count)
	var over := {}
	var over_count := {}
	for budget in budgets:
		var key: String = "%.1f" % float(budget)
		var n_over: int = 0
		for w in windows:
			if w > float(budget):
				n_over += 1
		over_count[key] = n_over
		over[key] = float(n_over) / windows.size() if not windows.is_empty() else 0.0
	return {
		"window_s": window_s,
		"windows": windows.size(),
		"worst_ms": max_value(windows),
		"over": over,
		"over_count": over_count,
	}


## Pools several windows_over_budget() results (one per run) into one.
static func pool_windows(results: Array) -> Dictionary:
	var total: int = 0
	var worst: float = 0.0
	var counts := {}
	for r in results:
		if typeof(r) != TYPE_DICTIONARY:
			continue
		total += int(r.get("windows", 0))
		worst = maxf(worst, float(r.get("worst_ms", 0.0)))
		var oc: Dictionary = r.get("over_count", {})
		for key in oc:
			counts[key] = int(counts.get(key, 0)) + int(oc[key])
	var over := {}
	for key in counts:
		over[key] = float(counts[key]) / total if total > 0 else 0.0
	return {"windows": total, "worst_ms": worst, "over": over, "over_count": counts}
