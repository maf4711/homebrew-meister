#!/usr/bin/env python3
"""Static text checks for the MeisterAI benchmark command.

Reads MeisterAI.sh and asserts the CLI dispatch and force gates are present.
Does not execute the script (the benchmark writes 256MB and uses the network).
"""

import unittest
from pathlib import Path

SOURCE = Path("/Users/a321/Developer/homebrew-meister/MeisterAI.sh")


def module_benchmark_area(text: str) -> str:
    """Return the module_benchmark function body, including its header."""
    start = text.find("module_benchmark()")
    if start < 0:
        return ""
    end = text.find("\n}\n", start)
    if end < 0:
        return ""
    return text[start : end + 2]


def help_text(text: str) -> str:
    """Return the MeisterAI -h heredoc."""
    start = text.find("cat << 'HELPEOF'")
    end = text.find("\nHELPEOF", start if start >= 0 else 0)
    if start < 0 or end < 0:
        return ""
    return text[start:end]


class BenchmarkCommandTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.text = SOURCE.read_text(encoding="utf-8")
        cls.benchmark = module_benchmark_area(cls.text)
        cls.help = help_text(cls.text)

    def assert_present(self, needle: str, haystack: str, label: str):
        if needle not in haystack:
            self.fail(f"{label}: missing {needle!r}")

    def test_command_dispatch(self):
        self.assert_present(
            '[ "${1:-}" = "benchmark" ]',
            self.text,
            "test_command_dispatch",
        )

    def test_module_benchmark_force(self):
        self.assert_present(
            "module_benchmark --force",
            self.text,
            "test_module_benchmark_force",
        )

    def test_local_force_zero(self):
        self.assertTrue(
            self.benchmark,
            "test_local_force_zero: module_benchmark() function area missing",
        )
        self.assert_present(
            "local force=0",
            self.benchmark,
            "test_local_force_zero",
        )

    def test_daily_skip_gated_by_force(self):
        self.assert_present(
            '[ "$force" -eq 0 ] && ! benchmark_should_run',
            self.text,
            "test_daily_skip_gated_by_force",
        )

    def test_firewall_self_heal_gated_by_force(self):
        self.assert_present(
            '[ "$force" -eq 0 ] && [ "$fw" = "OFF" ]',
            self.text,
            "test_firewall_self_heal_gated_by_force",
        )

    def test_gatekeeper_self_heal_gated_by_force(self):
        self.assert_present(
            '[ "$force" -eq 0 ] && [ "$gk" = "OFF" ]',
            self.text,
            "test_gatekeeper_self_heal_gated_by_force",
        )

    def test_help_contains_meisterai_benchmark(self):
        self.assertTrue(
            self.help,
            "test_help_contains_meisterai_benchmark: help text missing",
        )
        self.assert_present(
            "MeisterAI benchmark",
            self.help,
            "test_help_contains_meisterai_benchmark",
        )

    def test_comparison_table_runs_on_every_benchmark_exit(self):
        self.assert_present(
            "benchmark_comparison_table",
            self.benchmark,
            "test_comparison_table_runs_on_every_benchmark_exit",
        )
        self.assertGreaterEqual(
            self.benchmark.count("benchmark_comparison_table"),
            3,
            "table must print after a real run, a same-day skip, and a missing jq",
        )

    def test_comparison_table_uses_published_bandwidth(self):
        for anchor in ("614", "460", "307", "170", "153", "60", "128 GB", "M5 Ultra", "MacBook Neo 13\"", "Dieser Mac"):
            self.assert_present(anchor, self.text, "test_comparison_table_uses_published_bandwidth")


if __name__ == "__main__":
    unittest.main()
