"""Tests for compare-benchmarks.py, with small scripts in place of the two builds."""

import importlib.util
import io
import json
import pathlib
import tempfile
import unittest
from contextlib import redirect_stdout

SCRIPT = pathlib.Path(__file__).with_name("compare-benchmarks.py")
spec = importlib.util.spec_from_file_location("compare_benchmarks", SCRIPT)
compare = importlib.util.module_from_spec(spec)
spec.loader.exec_module(compare)


class CompareTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = pathlib.Path(folder.name)

    def build(self, name, exports, previews=(4.0,), status=0):
        """A stand-in for a build: round N prints the Nth number, and the last one after that."""
        path = self.folder / name
        path.write_text(
            f"""#!/usr/bin/env python3
import json, pathlib, sys
kind = sys.argv[1]
if kind == "record":
    pathlib.Path(sys.argv[2]).touch()
    sys.exit()
if kind == "export" and not pathlib.Path(sys.argv[2]).exists():
    sys.exit("no recording")
numbers = {{"export": {list(exports)}, "preview": {list(previews)}}}[kind]
turns = pathlib.Path(__file__ + "." + kind)
turn = len(turns.read_text()) if turns.exists() else 0
turns.write_text("x" * (turn + 1))
with open({str(self.folder / "order")!r}, "a") as order:
    order.write({name!r} + " " + kind + "\\n")
print("a line that is not a result")
print(json.dumps({{kind: numbers[min(turn, len(numbers) - 1)]}}))
sys.exit({status})
"""
        )
        path.chmod(0o755)
        return str(path)

    def run_compare(self, before, after, *more):
        output = io.StringIO()
        with redirect_stdout(output):
            status = compare.main(["--before", before, "--after", after, *more])
        return status, output.getvalue()

    def test_the_same_speed_passes(self):
        status, output = self.run_compare(self.build("old", [10]), self.build("new", [10]))
        self.assertEqual(status, 0)
        self.assertIn("export: 10.00 before, 10.00 after, +0.0%", output)

    def test_more_than_the_limit_fails_and_names_the_measurement(self):
        status, output = self.run_compare(self.build("old", [10]), self.build("new", [11.1]))
        self.assertEqual(status, 1)
        self.assertIn("::error::export went from 10.00 to 11.10, more than 10%.", output)
        self.assertNotIn("::error::preview", output)

    def test_a_little_slower_passes(self):
        self.assertEqual(self.run_compare(self.build("old", [10]), self.build("new", [10.9]))[0], 0)

    def test_faster_passes(self):
        self.assertEqual(self.run_compare(self.build("old", [10]), self.build("new", [5]))[0], 0)

    def test_one_slow_round_does_not_count(self):
        after = self.build("new", [30, 10, 30])
        self.assertEqual(self.run_compare(self.build("old", [10]), after, "--rounds", "3")[0], 0)

    def test_one_slow_round_of_the_old_build_hides_nothing(self):
        before = self.build("old", [30, 10, 30])
        self.assertEqual(self.run_compare(before, self.build("new", [12]), "--rounds", "3")[0], 1)

    def test_the_builds_take_turns_at_going_first(self):
        self.run_compare(self.build("old", [1]), self.build("new", [1]), "--rounds", "2")
        first = [line.split()[0] for line in (self.folder / "order").read_text().splitlines()[::2]]
        self.assertEqual(first, ["old", "new", "new", "old"])

    def test_a_benchmark_that_fails_is_an_error(self):
        with self.assertRaises(compare.subprocess.CalledProcessError):
            self.run_compare(self.build("old", [10]), self.build("new", [10], status=1))

    def test_a_new_measurement_is_shown_and_not_compared(self):
        self.assertEqual(compare.slower({}, {"export": 5}, 10), [])

    def test_a_measurement_that_went_missing_is_an_error(self):
        self.assertEqual(compare.missing({"export": 5, "preview": 1}, {"export": 5}), ["preview"])

    def test_every_round_is_saved(self):
        file = self.folder / "results.json"
        self.run_compare(
            self.build("old", [10, 9]), self.build("new", [8]), "--rounds", "2", "--save", str(file))
        saved = json.loads(file.read_text())
        self.assertEqual([numbers["export"] for numbers in saved["before"]], [10, 9])
        self.assertEqual(len(saved["after"]), 2)

    def test_without_an_old_build_it_only_measures(self):
        file = self.folder / "results.json"
        output = io.StringIO()
        with redirect_stdout(output):
            status = compare.main(
                ["--after", self.build("new", [8]), "--rounds", "2", "--save", str(file)])
        self.assertEqual(status, 0)
        self.assertEqual(json.loads(file.read_text())["before"], [])


if __name__ == "__main__":
    unittest.main()
