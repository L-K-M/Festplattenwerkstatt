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
    r"|%(?:(?P<pos>\d+)\$)?"  # optional explicit argument position, e.g. %1$@
    r"(?P<flags>[-+#0]*)"     # flags (no space flag)
    r"(?P<width>\*|\d+)?"     # width; * consumes an argument
    r"(?P<prec>\.\*|\.\d+)?" # precision; .* consumes an argument
    r"(?P<length>hh|h|ll|l|q|L|z|j|t)?"  # length modifier
    r"(?P<conv>[@a-zA-Z])"    # conversion character
)


class UnsupportedFormat(Exception):
    """The format uses a feature this checker refuses to guess about."""


class BrokenFormat(Exception):
    """The argument indexing is invalid."""


def argument_map(text):
    """Maps each argument index to its full conversion spec (length +
    conversion character, e.g. {1: "@", 2: "lld"}).

    %% is a literal percent and contributes nothing. Arguments without an
    explicit position are numbered in order of appearance. Reordering is safe
    only when the index-to-conversion mapping matches the key's: an unsafe
    reorder swaps which argument a conversion reads. Mixing explicit and
    implicit indexing, duplicate or non-contiguous explicit indices, and
    asterisk width/precision (which consumes an extra argument) are all
    rejected rather than guessed at.
    """
    mapping = {}
    implicit = 0
    seen_explicit = False
    seen_implicit = False
    for match in CONVERSION.finditer(text):
        if match.group(0) == "%%":
            continue
        if match.group("width") == "*" or (match.group("prec") or "").endswith("*"):
            raise UnsupportedFormat("asterisk width/precision consumes an argument")
        spec = (match.group("length") or "") + match.group("conv")
        if match.group("pos") is not None:
            seen_explicit = True
            index = int(match.group("pos"))
            if index in mapping:
                raise BrokenFormat("argument %d used twice" % index)
            mapping[index] = spec
        else:
            seen_implicit = True
            implicit += 1
            mapping[implicit] = spec
    if seen_explicit and seen_implicit:
        raise BrokenFormat("mixes explicit and implicit argument indexing")
    if seen_explicit and sorted(mapping) != list(range(1, len(mapping) + 1)):
        raise BrokenFormat("explicit argument indices are not 1..n: %s" % sorted(mapping))
    return mapping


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
    """(key, problem) for every German value whose argument-to-conversion
    mapping differs from the key's, or whose format this checker rejects."""
    problems = []
    for key, entry in strings.items():
        de = entry.get("localizations", {}).get("de")
        if de is None:
            continue
        try:
            expected = argument_map(key)
        except (UnsupportedFormat, BrokenFormat) as error:
            problems.append((key, "unsupported or broken key: %s" % error))
            continue
        for value, _ in values_of(de):
            try:
                actual = argument_map(value)
            except (UnsupportedFormat, BrokenFormat) as error:
                problems.append((key, "unsupported or broken de value %r: %s" % (value, error)))
                continue
            if actual != expected:
                problems.append((key, "argument mapping differs: %r" % value))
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
        self.assertEqual(argument_map("%%d"), {})
        self.assertEqual(argument_map("100%% done"), {})
        self.assertEqual(argument_map("%%@"), {})

    def test_percent_followed_by_space_is_not_a_placeholder(self):
        self.assertEqual(argument_map("75% free"), {})

    def test_full_conversion_lengths_stay_distinct(self):
        self.assertEqual(argument_map("%d"), {1: "d"})
        self.assertEqual(argument_map("%lld"), {1: "lld"})
        self.assertEqual(argument_map("%llu"), {1: "llu"})
        self.assertEqual(argument_map("%hhd"), {1: "hhd"})
        self.assertNotEqual(argument_map("%lld"), argument_map("%llu"))

    def test_flags_width_precision_are_skipped_but_conversion_is_kept(self):
        self.assertEqual(argument_map("%05d"), {1: "d"})
        self.assertEqual(argument_map("%5.2f"), {1: "f"})
        self.assertEqual(argument_map("%-10@"), {1: "@"})

    def test_implicit_arguments_are_numbered_in_order(self):
        self.assertEqual(argument_map("%@ free, shared by %lld volumes"), {1: "@", 2: "lld"})

    def test_unsafe_reorder_without_positions_fails(self):
        key = argument_map("%@ free, shared by %lld volumes")
        self.assertNotEqual(argument_map("%lld Volumes, %@ frei"), key)

    def test_explicit_reorder_with_wrong_mapping_fails(self):
        key = argument_map("%@ free, shared by %lld volumes")
        self.assertNotEqual(argument_map("%1$lld Volumes, %2$@ frei"), key)

    def test_safe_reorder_with_matching_positions_passes(self):
        key = argument_map("%@ free, shared by %lld volumes")
        self.assertEqual(argument_map("%2$lld Volumes, %1$@ frei"), key)
        self.assertEqual(argument_map("%1$@ frei, %2$lld Volumes"), key)
        # Same conversions in the same implicit order are safe too.
        self.assertEqual(argument_map("%@ frei, %lld Volumes"), key)

    def test_duplicate_explicit_index_fails(self):
        with self.assertRaises(BrokenFormat):
            argument_map("%1$@ %1$@")
        self.assertNotEqual(argument_map("%@ %@"), {1: "@"})

    def test_mixed_explicit_and_implicit_indexing_fails(self):
        with self.assertRaises(BrokenFormat):
            argument_map("%@ %1$@")

    def test_non_contiguous_explicit_indices_fail(self):
        with self.assertRaises(BrokenFormat):
            argument_map("%2$@ alone")

    def test_asterisk_width_or_precision_is_unsupported(self):
        with self.assertRaises(UnsupportedFormat):
            argument_map("%*d")
        with self.assertRaises(UnsupportedFormat):
            argument_map("%. *f" .replace(" ", ""))  # %.*f
        # A key of %d must not match a value of %*d: the asterisk consumes an
        # extra argument, so the mappings could never be compared safely.
        strings = {"%d": {"localizations": {"de": {"stringUnit": {"state": "translated", "value": "%*d"}}}}}
        problems = placeholder_problems(strings)
        self.assertEqual(len(problems), 1)
        self.assertIn("unsupported", problems[0][1])

    def test_mixed_literal_and_real_placeholders(self):
        self.assertEqual(argument_map("100%% of %@ used"), {1: "@"})
        self.assertEqual(argument_map("%@ of %lld bytes (100%%)"), {1: "@", 2: "lld"})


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
        self.assertEqual(len(placeholder_problems(bad)), 1)

    def de(self, value):
        return {"localizations": {"de": {"stringUnit": {"state": "translated", "value": value}}}}

    def test_shared_free_space_key_rejects_unsafe_reorders(self):
        key = "%@ free, shared by %lld volumes"
        # Implicit swap: %lld would read argument 1, which the key gives to %@.
        self.assertEqual(len(placeholder_problems({key: self.de("%lld Volumes, %@ frei")})), 1)
        # Explicit positions assigned to the wrong conversions.
        self.assertEqual(len(placeholder_problems({key: self.de("%1$lld Volumes, %2$@ frei")})), 1)
        # Safe reorder: explicit positions matching the key's implicit mapping.
        self.assertEqual(placeholder_problems({key: self.de("%2$lld Volumes, %1$@ frei")}), [])

    def test_duplicate_positional_index_is_rejected(self):
        self.assertEqual(len(placeholder_problems({"%@ %@": self.de("%1$@ %1$@")})), 1)
        self.assertEqual(placeholder_problems({"%@ %@": self.de("%2$@ %1$@")}), [])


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
