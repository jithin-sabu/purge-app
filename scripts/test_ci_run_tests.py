"""Checks how ci-run-tests.py splits the unit tests: every suite runs once."""
import importlib.util
import pathlib
import tempfile
import unittest

HERE = pathlib.Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("ci_run_tests", HERE / "ci-run-tests.py")
runner = importlib.util.module_from_spec(spec)
spec.loader.exec_module(runner)


class SplitTests(unittest.TestCase):
    def setUp(self):
        self.counts, self.home = runner.find_suites(HERE.parent / "PurgeTests")
        self.groups = runner.split(self.counts, self.home, runner.PROCESSES)

    def test_every_suite_is_in_exactly_one_group(self):
        placed = sorted([s for group in self.groups for s in group] + list(runner.STRESS_SUITES))
        self.assertEqual(placed, sorted(self.counts))

    def test_the_stress_suites_still_exist(self):
        for suite in runner.STRESS_SUITES:
            self.assertIn(suite, self.counts)

    def test_suites_that_use_the_real_home_share_the_first_process(self):
        self.assertTrue(self.home)
        self.assertLessEqual(self.home, set(self.groups[0]))

    def test_the_first_process_skips_exactly_what_the_others_run(self):
        runs = runner.filters(self.groups)
        skipped = {a.removeprefix("-skip-testing:") for a in runs[0][1]}
        named = {a.removeprefix("-only-testing:") for _, args in runs[1:] for a in args}
        stress = {f"PurgeTests/{suite}" for suite in runner.STRESS_SUITES}
        self.assertEqual(skipped, named | stress)

    def test_no_group_is_much_bigger_than_another(self):
        sizes = [sum(self.counts[s] for s in group) for group in self.groups]
        self.assertLess(max(sizes) - min(sizes), max(sizes) * 0.2)


class ParsingTests(unittest.TestCase):
    def suites(self, source):
        with tempfile.TemporaryDirectory() as folder:
            (pathlib.Path(folder) / "A.swift").write_text(source)
            return runner.find_suites(folder)

    def test_reads_attributes_nesting_and_extensions(self):
        counts, home = self.suites(
            '@Suite("One", .serialized)\n@MainActor\nstruct One {\n    @Test func a() {}\n'
            '    struct Inner {\n        @Test("b") func b() {}\n    }\n}\n'
            '@MainActor final class Two {\n    @MainActor @Test func c() {}\n}\n'
            'extension One {\n    @Test func d() {}\n}\nstruct Helper {}\n'
        )
        self.assertEqual(counts, {"One": 3, "Two": 1})
        self.assertEqual(home, set())

    def test_a_comment_about_tests_is_not_a_test(self):
        counts, _ = self.suites("struct One {\n    // see @Test in Two\n    @Test func a() {}\n}\n")
        self.assertEqual(counts, {"One": 1})


if __name__ == "__main__":
    unittest.main()
