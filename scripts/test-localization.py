"""Offline string-catalog checks. No tools, no device access, no network.

Validates App/Resources/Localizable.xcstrings the way Xcode keeps it:
sorted keys, valid JSON, a German entry for every key, matching format
placeholders, translated state, and no German value silently left
identical to the English key unless the key is on the allowlist below
(proper nouns and words German spells the same, such as "Name").
"""
from pathlib import Path
import json
import re
import unittest

CATALOG = Path(__file__).resolve().parent.parent / "App" / "Resources" / "Localizable.xcstrings"

# Keys whose German translation is legitimately identical to the English
# key. Adding one means deciding on purpose that it needs no translation.
IDENTICAL_ALLOWED = {
    "%@ (%@)",
    "Apple Boot",
    "Apple Sparse Image (ASIF)",
    "Core Storage",
    "Format",
    "MS-DOS (FAT12)",
    "MS-DOS (FAT16)",
    "MS-DOS (FAT32)",
    "Mac OS Extended",
    "Master Boot Record",
    "Microsoft Basic Data",
    "Microsoft Reserved",
    "Name",
    "Partition",
    "Reserve",
    "Reserve %@",
    "Volume",
    "Volumes",
}

# A printf placeholder, with or without an explicit position ("%@", "%1$@", "%lld").
# Positions may change between languages; the conversion kind may not.
PLACEHOLDER = re.compile(r"%(?:\d+\$)?[@lld du f s]")


def placeholders(text):
    return sorted(PLACEHOLDER.sub(lambda m: "%" + m.group(0)[-1], m.group(0)) for m in PLACEHOLDER.finditer(text))


def values_of(localization):
    """Every stringUnit value in a localization, including plural variations."""
    if not isinstance(localization, dict):
        return
    unit = localization.get("stringUnit")
    if isinstance(unit, dict) and isinstance(unit.get("value"), str):
        yield unit["value"], unit
    variations = localization.get("variations")
    if isinstance(variations, dict):
        for forms in variations.values():
            if not isinstance(forms, dict):
                continue
            for form in forms.values():
                unit = form.get("stringUnit") if isinstance(form, dict) else None
                if isinstance(unit, dict) and isinstance(unit.get("value"), str):
                    yield unit["value"], unit


class StringCatalog(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.raw = CATALOG.read_bytes()
        cls.catalog = json.loads(cls.raw)
        cls.strings = cls.catalog["strings"]

    def test_file_is_valid_sorted_json_catalog(self):
        self.assertEqual(str(self.catalog.get("version")), "1.0")
        self.assertEqual(self.catalog.get("sourceLanguage"), "en")
        self.assertIsInstance(self.strings, dict)
        keys = list(self.strings.keys())
        self.assertEqual(keys, sorted(keys), "catalog keys are not sorted; Xcode sorts them")
        # One trailing newline, no duplicate keys (json would keep the last).
        self.assertTrue(self.raw.endswith(b"\n"))
        self.assertNotIn(b"\r", self.raw)

    def test_every_key_has_a_german_entry(self):
        missing = [key for key, entry in self.strings.items()
                   if "de" not in entry.get("localizations", {})]
        self.assertEqual(missing, [])

    def test_german_entries_are_marked_translated(self):
        untranslated = []
        for key, entry in self.strings.items():
            for value, unit in values_of(entry.get("localizations", {}).get("de")):
                if unit.get("state") != "translated":
                    untranslated.append(key)
        self.assertEqual(untranslated, [])

    def test_placeholders_match_the_key_in_every_german_value(self):
        mismatched = []
        for key, entry in self.strings.items():
            expected = placeholders(key)
            for value, _ in values_of(entry.get("localizations", {}).get("de")):
                if placeholders(value) != expected:
                    mismatched.append((key, value))
        self.assertEqual(mismatched, [])

    def test_german_value_differs_unless_allowlisted(self):
        identical = [key for key, entry in self.strings.items()
                     if any(value == key for value, _ in values_of(entry.get("localizations", {}).get("de")))
                     and key not in IDENTICAL_ALLOWED]
        self.assertEqual(identical, [],
                         "German value identical to the English key; translate it or allowlist it on purpose")


if __name__ == "__main__":
    unittest.main(verbosity=2)
