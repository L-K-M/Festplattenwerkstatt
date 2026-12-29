"""Offline string-catalog checks. No tools, no device access, no network.

Validates App/Resources/Localizable.xcstrings the way Xcode keeps it:
sorted keys, valid JSON with no duplicate keys, a German entry for every
key, non-empty and marked translated, matching printf placeholders, and no
German value silently left identical to the English key unless the key is
on the allowlist below (proper nouns and words German spells the same,
such as "Name").

This checker does NOT scan Swift sources for literals missing from the
catalog; that direction is not covered here.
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

# A printf conversion: %% (literal percent, not a placeholder) or
# %[position$][flags][width][.precision][length]conversion.
# Flags deliberately exclude the space flag: "75% free" is a literal
# percent, not a conversion, in this catalog. The length modifier and the
# conversion character are captured whole, so %lld and %llu stay distinct.
CONVERSION = re.compile(
    r"%%"
    r"|%(?:\d+\$)?"          # optional argument position, e.g. %1$@
    r"[-+#0]*"               # flags (no space flag)
    r"(?:\d+|\*)?"           # width
    r"(?:\.(?:\d+|\*))?"     # precision
    r"(hh|h|ll|l|q|L|z|j|t)?" # length modifier
    r"([@a-zA-Z])"           # conversion character
)


def placeholders(text):
    """Full conversion specs (length + conversion char) in `text`, sorted.

    %% is a literal percent and contributes nothing. Argument positions are
    dropped, so a translation may safely reorder the arguments.
    """
    result = []
    for match in CONVERSION.finditer(text):
        if match.group(0) == "%%":
            continue
        result.append((match.group(1) or "") + match.group(2))
    return sorted(result)


def load_catalog(path):
    """Returns (raw bytes, catalog, duplicate keys). json.loads alone would
    silently keep the last of duplicate keys; the hook records them."""
    raw = path.read_bytes()
    duplicates = []

    def hook(pairs):
        seen = set()
        for key, _ in pairs:
            if key in seen and key not in duplicates:
                duplicates.append(key)
            seen.add(key)
        return dict(pairs)

    return raw, json.loads(raw, object_pairs_hook=hook), duplicates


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


def german_problems(strings):
    """(key, problem) for every key whose German entry is missing, has no
    value, is empty, or is not marked translated."""
    problems = []
    for key, entry in strings.items():
        de = entry.get("localizations", {}).get("de")
        if de is None:
            problems.append((key, "missing de"))
            continue
        values = list(values_of(de))
        if not values:
            problems.append((key, "de has no stringUnit value"))
        for value, unit in values:
            if value == "":
                problems.append((key, "empty de value"))
            elif unit.get("state") != "translated":
                problems.append((key, "de state is %r" % unit.get("state")))
    return problems


def placeholder_problems(strings):
    """(key, de value) pairs whose placeholders do not match the key's."""
    problems = []
    for key, entry in strings.items():
        de = entry.get("localizations", {}).get("de")
        if de is None:
            continue
        expected = placeholders(key)
        for value, _ in values_of(de):
            if placeholders(value) != expected:
                problems.append((key, value))
    return problems


def identical_problems(strings):
    """Keys whose German value equals the key without being allowlisted."""
    return [key for key, entry in strings.items()
            if any(value == key for value, _ in values_of(entry.get("localizations", {}).get("de")))
            and key not in IDENTICAL_ALLOWED]


class StringCatalog(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.raw, cls.catalog, cls.duplicates = load_catalog(CATALOG)
        cls.strings = cls.catalog["strings"]

    def test_file_is_valid_sorted_json_catalog_without_duplicate_keys(self):
        self.assertEqual(str(self.catalog.get("version")), "1.0")
        self.assertEqual(self.catalog.get("sourceLanguage"), "en")
        self.assertIsInstance(self.strings, dict)
        keys = list(self.strings.keys())
        self.assertEqual(keys, sorted(keys), "catalog keys are not sorted; Xcode sorts them")
        self.assertEqual(self.duplicates, [], "duplicate keys in catalog JSON")
        # One trailing newline, no carriage returns.
        self.assertTrue(self.raw.endswith(b"\n"))
        self.assertNotIn(b"\r", self.raw)

    def test_every_key_has_a_nonempty_translated_german_entry(self):
        self.assertEqual(german_problems(self.strings), [])

    def test_placeholders_match_the_key_in_every_german_value(self):
        self.assertEqual(placeholder_problems(self.strings), [])

    def test_german_value_differs_unless_allowlisted(self):
        self.assertEqual(identical_problems(self.strings), [],
                         "German value identical to the English key; translate it or allowlist it on purpose")


class PlaceholderParsing(unittest.TestCase):
    """Synthetic strings only; the catalog itself is covered above."""

    def test_escaped_percent_is_literal_not_a_placeholder(self):
        self.assertEqual(placeholders("%%d"), [])
        self.assertEqual(placeholders("100%% done"), [])
        self.assertEqual(placeholders("%%@"), [])

    def test_percent_followed_by_space_is_not_a_placeholder(self):
        self.assertEqual(placeholders("75% free"), [])

    def test_full_conversion_lengths_stay_distinct(self):
        self.assertEqual(placeholders("%d"), ["d"])
        self.assertEqual(placeholders("%lld"), ["lld"])
        self.assertEqual(placeholders("%llu"), ["llu"])
        self.assertEqual(placeholders("%hhd"), ["hhd"])
        self.assertNotEqual(placeholders("%lld"), placeholders("%llu"))

    def test_flags_width_precision_are_skipped_but_conversion_is_kept(self):
        self.assertEqual(placeholders("%05d"), ["d"])
        self.assertEqual(placeholders("%5.2f"), ["f"])
        self.assertEqual(placeholders("%-10@"), ["@"])

    def test_positional_arguments_may_be_reordered_safely(self):
        self.assertEqual(placeholders("%1$@ and %2$@"), placeholders("%@ and %@"))
        self.assertEqual(placeholders("%2$lld, %1$@"), placeholders("%lld, %@"))
        self.assertNotEqual(placeholders("%1$@ %2$@"), placeholders("%@"))

    def test_mixed_literal_and_real_placeholders(self):
        self.assertEqual(placeholders("100%% of %@ used"), ["@"])
        self.assertEqual(placeholders("%@ of %lld bytes (100%%)"), ["@", "lld"])


class SyntheticCatalog(unittest.TestCase):
    def test_duplicate_keys_are_reported(self):
        _, catalog, duplicates = load_catalog_from_text('{"strings": {"A": {}, "A": {}}}')
        self.assertEqual(duplicates, ["A"])
        self.assertEqual(list(catalog["strings"].keys()), ["A"])

    def test_empty_german_value_is_flagged(self):
        strings = {"Hello": {"localizations": {"de": {"stringUnit": {"state": "translated", "value": ""}}}}}
        problems = german_problems(strings)
        self.assertEqual(problems, [("Hello", "empty de value")])

    def test_missing_german_entry_is_flagged(self):
        self.assertEqual(german_problems({"Hello": {"localizations": {}}}), [("Hello", "missing de")])

    def test_placeholder_mismatch_and_reordering(self):
        good = {"%@ free": {"localizations": {"de": {"stringUnit": {"state": "translated", "value": "%1$@ frei"}}}}}
        self.assertEqual(placeholder_problems(good), [])
        bad = {"%@ of %@ used": {"localizations": {"de": {"stringUnit": {"state": "translated", "value": "%@ genutzt"}}}}}
        self.assertEqual(placeholder_problems(bad), [("%@ of %@ used", "%@ genutzt")])


def load_catalog_from_text(text):
    raw = text.encode()
    duplicates = []

    def hook(pairs):
        seen = set()
        for key, _ in pairs:
            if key in seen and key not in duplicates:
                duplicates.append(key)
            seen.add(key)
        return dict(pairs)

    return raw, json.loads(raw, object_pairs_hook=hook), duplicates


if __name__ == "__main__":
    unittest.main(verbosity=2)
