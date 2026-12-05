"""Checks the Python reference statistic against textbook values.

The GDScript port is checked against the same numbers in tests/run_tests.gd.
Runs with pytest or with the standard library:
    python -I -m unittest discover -s tests
"""

import math
import statistics
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / "reference"))

import stats_ref as s  # noqa: E402


class SpecialFunctions(unittest.TestCase):
    def test_log_gamma_matches_math(self):
        for x in (0.1, 0.5, 1.0, 1.5, 2.0, 3.7, 10.0, 55.5, 170.0):
            self.assertAlmostEqual(s.log_gamma(x), math.lgamma(x), places=9, msg=x)

    def test_inc_beta_closed_forms(self):
        for x in (0.01, 0.3, 0.5, 0.77, 0.99):
            self.assertAlmostEqual(s.reg_inc_beta(1.0, 1.0, x), x, places=12)
            self.assertAlmostEqual(s.reg_inc_beta(3.0, 1.0, x), x**3, places=12)
            self.assertAlmostEqual(s.reg_inc_beta(1.0, 2.0, x), 1 - (1 - x) ** 2, places=12)
            # symmetry I_x(a, b) = 1 - I_{1-x}(b, a)
            self.assertAlmostEqual(s.reg_inc_beta(2.5, 0.5, x), 1 - s.reg_inc_beta(0.5, 2.5, 1 - x), places=12)

    def test_inc_beta_edges(self):
        self.assertEqual(s.reg_inc_beta(2.0, 3.0, 0.0), 0.0)
        self.assertEqual(s.reg_inc_beta(2.0, 3.0, 1.0), 1.0)

    def test_t_table_critical_values(self):
        # two-sided 5 % critical values from any t table
        for t, df in ((12.706205, 1), (4.302653, 2), (2.776445, 4), (2.228139, 10), (2.042272, 30)):
            self.assertAlmostEqual(s.t_two_sided_p(t, df), 0.05, places=6, msg=df)
        # two-sided 1 %
        self.assertAlmostEqual(s.t_two_sided_p(3.169273, 10), 0.01, places=6)

    def test_t_large_df_is_normal(self):
        self.assertAlmostEqual(s.t_two_sided_p(1.959964, 1e7), 0.05, places=5)

    def test_t_edges(self):
        self.assertEqual(s.t_two_sided_p(0.0, 5.0), 1.0)
        self.assertEqual(s.t_two_sided_p(math.inf, 5.0), 0.0)
        self.assertEqual(s.t_two_sided_p(2.0, 0.0), 1.0)


class Descriptive(unittest.TestCase):
    def test_mean_sd_match_statistics(self):
        data = [44.1, 45.2, 43.8, 44.9, 45.6, 44.3]
        self.assertAlmostEqual(s.mean(data), statistics.fmean(data), places=12)
        self.assertAlmostEqual(s.sd(data), statistics.stdev(data), places=12)

    def test_short_inputs(self):
        self.assertEqual(s.mean([]), 0.0)
        self.assertEqual(s.sd([5.0]), 0.0)
        self.assertEqual(s.percentile([], 50), 0.0)

    def test_percentile_linear(self):
        data = [10.0, 20.0, 30.0, 40.0, 50.0]
        self.assertEqual(s.percentile(data, 50), 30.0)
        self.assertAlmostEqual(s.percentile(data, 95), 48.0)
        self.assertAlmostEqual(s.percentile(data, 25), 20.0)
        self.assertEqual(s.percentile(data, 0), 10.0)
        self.assertEqual(s.percentile(data, 100), 50.0)
        self.assertEqual(s.percentile([3.0, 1.0, 2.0], 50), 2.0)  # unsorted input

    def test_summarize(self):
        r = s.summarize([10.0, 20.0, 30.0, 40.0, 50.0])
        self.assertEqual(r["frames"], 5)
        self.assertAlmostEqual(r["fps"], 1000 / 30)
        self.assertAlmostEqual(r["p99_ms"], 49.6)


class Welch(unittest.TestCase):
    def test_equal_variance_equal_n_df(self):
        # equal n and equal variance: Welch df = 2n - 2
        a = [1.0, 2.0, 3.0, 4.0]
        b = [2.0, 3.0, 4.0, 5.0]
        w = s.welch(a, b)
        self.assertAlmostEqual(w["df"], 6.0)
        self.assertAlmostEqual(w["t"], 1.0 / math.sqrt(2 * (5 / 3) / 4))

    def test_zero_variance(self):
        w = s.welch([5.0, 5.0], [5.0, 5.0])
        self.assertEqual((w["t"], w["p"]), (0.0, 1.0))
        w = s.welch([5.0, 5.0], [4.0, 4.0])
        self.assertEqual(w["p"], 0.0)
        self.assertTrue(math.isinf(w["t"]) and w["t"] < 0)

    def test_too_few(self):
        self.assertEqual(s.welch([1.0], [2.0, 3.0])["p"], 1.0)


class Verdict(unittest.TestCase):
    def test_cases(self):
        expected = {
            "faster": s.FASTER,
            "neutral": s.NEUTRAL,
            "few": s.NEED_MORE,
            "trend": s.NEED_MORE,
            "below_noise": s.NEUTRAL,
            "slower": s.SLOWER,
        }
        for name, (a, b) in s.CASES.items():
            self.assertEqual(s.judge(a, b)["verdict"], expected[name], name)

    def test_below_noise_is_significant_but_neutral(self):
        a, b = s.CASES["below_noise"]
        r = s.judge(a, b)
        self.assertLess(r["p"], 0.05)
        self.assertLess(abs(r["delta_ms"]), r["noise_ms"])

    def test_min_runs_option(self):
        a, b = s.CASES["few"]
        self.assertEqual(s.judge(a, b, min_runs=3)["verdict"], s.FASTER)

    def test_wins_counts_pairs_in_order(self):
        r = s.judge([10, 10, 10, 10], [9, 11, 9, 11])
        self.assertEqual((r["wins_b"], r["pairs"]), (2, 4))

    def test_identical_runs(self):
        r = s.judge([20.0] * 4, [20.0] * 4)
        self.assertEqual(r["verdict"], s.NEUTRAL)


class Windows(unittest.TestCase):
    def test_reference_frames(self):
        r = s.windows_over_budget(s.WINDOW_FRAMES)
        self.assertEqual(r["windows"], 3)
        self.assertEqual(r["over_count"], {"33.3": 1, "16.7": 2})
        self.assertAlmostEqual(r["worst_ms"], 40.0)

    def test_partial_only(self):
        r = s.windows_over_budget([50.0] * 10)
        self.assertEqual(r["windows"], 1)
        self.assertEqual(r["over"]["33.3"], 1.0)

    def test_empty(self):
        r = s.windows_over_budget([])
        self.assertEqual((r["windows"], r["worst_ms"], r["over"]["16.7"]), (0, 0.0, 0.0))

    def test_window_value_is_mean_not_max(self):
        # one 100 ms hitch among 16 ms frames does not push a 5 s window over 33.3
        frames = [16.0] * 310 + [100.0]
        r = s.windows_over_budget(frames)
        self.assertEqual(r["windows"], 1)
        self.assertEqual(r["over"]["33.3"], 0.0)


if __name__ == "__main__":
    unittest.main()
