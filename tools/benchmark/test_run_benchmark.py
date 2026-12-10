#!/usr/bin/env python3
"""Stdlib-only harness logic tests for run_benchmark.py (issue #64).

No engines, no network, no builds: python3 -m unittest discover
-s tools/benchmark -p 'test_*.py'
"""
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_benchmark as bench


class RunTimedFailureTests(unittest.TestCase):
    def test_failed_engine_aborts_with_stderr(self):
        with self.assertRaises(RuntimeError) as caught:
            bench.run_timed([sys.executable, "-c",
                             "import sys; sys.stderr.write('engine boom'); sys.exit(3)"])
        self.assertIn("engine boom", str(caught.exception))
        self.assertIn("3", str(caught.exception))

    def test_successful_engine_returns_stdout(self):
        stdout, _rss, rc = bench.run_timed(
            [sys.executable, "-c", "print('MEDIAN_MS 1.5')"])
        self.assertEqual(rc, 0)
        self.assertIn("MEDIAN_MS 1.5", stdout)


class HeadingPreservedTests(unittest.TestCase):
    def test_rust_plain_structured_line_is_not_a_heading(self):
        self.assertFalse(bench.heading_preserved(
            "rust", "S: Season results\nS: The season ended on Sunday.\n"))

    def test_rust_marked_heading_counts(self):
        self.assertTrue(bench.heading_preserved(
            "rust", "S: Heading level 2: Season results\nS: Falcons | 12 | 36\n"))

    def test_rust_heading_words_inside_paragraph_do_not_count(self):
        self.assertFalse(bench.heading_preserved(
            "rust", "S: Read the Season results below.\nP: Heading level 2: Season results\n"))

    def test_swift_and_defuddle_need_the_heading_flag(self):
        self.assertTrue(bench.heading_preserved("swift", "H: Season results\n"))
        self.assertFalse(bench.heading_preserved("swift", "P: Season results\n"))
        self.assertFalse(bench.heading_preserved("defuddle", "P: Season results\n"))


class MedianLatencyTests(unittest.TestCase):
    def test_six_fixtures_true_median_not_upper_middle(self):
        # Old code returned sorted()[3] == 4.0 here.
        self.assertEqual(bench.median_latency([6.0, 1.0, 4.0, 2.0, 5.0, 3.0]), 3.5)

    def test_odd_count(self):
        self.assertEqual(bench.median_latency([9.0, 1.0, 5.0]), 5.0)


if __name__ == "__main__":
    unittest.main()
