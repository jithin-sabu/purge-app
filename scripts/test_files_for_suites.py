import importlib.util
import re
import unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location("files_for_suites", Path(__file__).with_name("files-for-suites.py"))
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)

TESTS = Path(__file__).resolve().parent.parent / "PurgeTests"


def names(suites, **files):
    sources = {Path(name.replace("__", "/") + ".swift"): text for name, text in files.items()}
    return {path.stem for path in module.files_for(suites, sources)}


class FilesForSuitesTests(unittest.TestCase):
    def test_takes_the_suite_and_support_and_leaves_the_rest(self):
        found = names(["ATests"], ATests="struct ATests {}", BTests="struct BTests {}", Support__Fake="struct Fake {}")
        self.assertEqual(found, {"ATests", "Fake"})

    def test_follows_helpers_from_file_to_file(self):
        found = names(
            ["ATests"],
            ATests="struct ATests { let h = Helper() }",
            BTests="struct BTests {}\nstruct Helper { let d = deeper() }",
            CTests="func deeper() -> Int { 1 }",
            DTests="struct DTests {}",
        )
        self.assertEqual(found, {"ATests", "BTests", "CTests"})

    def test_a_private_helper_with_the_same_name_is_not_followed(self):
        found = names(["ATests"], ATests="struct ATests { let h = Helper() }", BTests="private struct Helper {}")
        self.assertEqual(found, {"ATests"})

    def test_finds_members_added_in_an_extension(self):
        found = names(
            ["ATests"],
            ATests="struct ATests { let u = url.trashed }",
            BTests="extension URL {\n    var trashed: Bool { true }\n}",
            CTests="private extension URL {\n    var trashed: Bool { true }\n}",
        )
        self.assertEqual(found, {"ATests", "BTests"})

    def test_a_variable_inside_a_method_is_not_a_member(self):
        found = names(
            ["ATests"],
            ATests="struct ATests { let folder = 1 }",
            BTests="extension BTests {\n    func check() {\n        let folder = 2\n    }\n}",
        )
        self.assertEqual(found, {"ATests"})

    def test_a_conformance_always_counts(self):
        found = names(["ATests"], ATests="struct ATests {}", BTests="extension URL: Named {\n}")
        self.assertEqual(found, {"ATests", "BTests"})

    def test_takes_every_file_that_extends_the_suite(self):
        found = names(["ATests"], ATests="struct ATests {}", More="extension ATests {\n    @Test func more() {}\n}")
        self.assertEqual(found, {"ATests", "More"})

    def test_declaring_leaves_out_support_and_helpers(self):
        sources = {
            Path("ATests.swift"): "struct ATests { let h = Helper() } // BTests",
            Path("BTests.swift"): "struct BTests {}\nstruct Helper {}",
            Path("More.swift"): "extension ATests {}",
            Path("Support/Fake.swift"): "struct Fake {}",
        }
        self.assertEqual({path.name for path in module.declaring("ATests", sources)}, {"ATests.swift", "More.swift"})

    def test_extra_finds_what_only_the_other_side_has(self):
        here = {Path("ATests.swift"): "struct ATests {}", Path("Kept.swift"): "struct Moved {}"}
        there = {
            Path("ATests.swift"): "struct ATests {}",
            Path("More.swift"): "extension ATests {}",
            Path("Kept.swift"): "extension ATests {}",
            Path("BTests.swift"): "struct BTests {}",
        }
        found = module.extra(["ATests", "BTests"], here, there)
        self.assertEqual({path.name for path in found}, {"More.swift", "Kept.swift"})

    def test_takes_an_extension_that_names_the_outer_type(self):
        found = names(["ATests"], ATests="struct ATests {}", More="extension Outer.ATests {\n    @Test func more() {}\n}")
        self.assertEqual(found, {"ATests", "More"})

    def test_no_real_test_can_be_left_out_of_its_suite(self):
        """A suite's test in a file that isn't compiled would be skipped without a word."""
        top = re.compile(r"^(?:@\w+(?:\([^)]*\))?\s+)*(?:\w+\s+)*?(?:struct|class|enum|actor|extension)\s+(?:\w+\.)*(\w+)")
        tests = 0
        for path in TESTS.rglob("*.swift"):
            text = module.without_comments(path.read_text())
            suite = None
            for line in text.splitlines():
                if match := top.match(line):
                    suite = match[1]
                if re.match(r"\s*(?:@\w+(?:\([^)]*\))?\s+)*@Test\b", line):
                    tests += 1
                    self.assertIsNotNone(suite, f"{path.name}: {line.strip()} is outside any suite")
                    self.assertRegex(text, module.SUITE.format(suite), f"{path.name} isn't found for {suite}")
        self.assertGreater(tests, 1000)

    def test_a_comment_is_not_a_mention(self):
        found = names(["ATests"], ATests="struct ATests {} // see Helper", BTests="struct Helper {}")
        self.assertEqual(found, {"ATests"})

    def test_an_unknown_suite_is_an_error(self):
        with self.assertRaises(LookupError):
            names(["Nope"], ATests="struct ATests {}")

    def test_the_real_file_names_are_unique_and_have_no_spaces(self):
        """Xcode picks the files to compile by name alone, from a list split on spaces."""
        files = [path.name for path in TESTS.rglob("*.swift")]
        self.assertEqual(len(files), len(set(files)))
        self.assertFalse([name for name in files if " " in name])


if __name__ == "__main__":
    unittest.main()
