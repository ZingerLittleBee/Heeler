#!/usr/bin/env python3
"""Check Heeler's String Catalogs, and sync them with a build's strings.

Heeler ships English plus every language its catalogs hold. A new string may
ship in English until someone translates it (ADR 0041), so an untranslated key
is reported, never failed. The check fails on what breaks a shipped language:
a translation whose format specifiers differ from its English source, which
garbles the text or crashes when it is formatted, and a permission prompt
(an `NS…UsageDescription` in InfoPlist.xcstrings) missing in a language,
which iOS would show in English.

Xcode syncs Localizable.xcstrings with the code only when it builds in the
IDE. `--sync` runs Xcode's `xcstringstool sync` on the `.stringsdata` files a
command-line build leaves in DerivedData, so the catalog gains the keys the
code uses and marks the rest stale, as an IDE build would.

    python3 scripts/check-localizations.py                  # summary per language
    python3 scripts/check-localizations.py --list zh-Hans   # and its untranslated keys
    python3 scripts/check-localizations.py --sync build/DerivedData-simulator
"""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RESOURCES = Path("Sources/Heeler/Resources")
LOCALIZABLE = RESOURCES / "Localizable.xcstrings"
INFO_PLIST = RESOURCES / "InfoPlist.xcstrings"
# The targets whose resources include Localizable.xcstrings (project.yml).
CATALOG_TARGETS = ("Heeler", "HeelerWidgets", "HeelerNotificationService", "HeelerExtensionCore", "HeelerCore", "HeelerChatCore", "HeelerTransport", "HeelerDomain")
EXTENSION_CATALOGS: dict[str, Path] = {
    "HeelerNotificationService": Path("Sources/HeelerNotificationService/Resources/Localizable.xcstrings"),
    "HeelerWidgets": Path("Sources/HeelerWidgets/Resources/Localizable.xcstrings"),
}

# Info.plist purpose strings, which iOS shows in its permission prompts.
PERMISSION_PROMPT = re.compile(r"NS\w+UsageDescription")
SPECIFIER = re.compile(
    r"%(?:(\d+)\$)?[-+0#']*\d*(?:\.\d+)?(hh|h|ll|l|q|z|t|j)?([@dDiuUxXoOfFeEgGaAcCsSp])")
SUBSTITUTION = re.compile(r"%(?:(\d+)\$)?#@(\w+)@")
FULLWIDTH_LEADING_PUNCT = frozenset("（【「『《〈〔［｛")
FULLWIDTH_TRAILING_PUNCT = frozenset("、，。：；！？）】」』》〉〕］｝")
KNOWN_STALE_KEYS = frozenset({
    "/%@ is not in the menu. Pick a command from the menu, or open the terminal to run it.",
    "Uploading the Host Helper",
})


def load(path: Path) -> tuple[dict, bool]:
    """The catalog, and whether its file ends with a newline."""
    text = path.read_text(encoding="utf-8")
    return json.loads(text), text.endswith("\n")


def dump(catalog: dict, newline: bool) -> str:
    """The catalog as Xcode writes it, so a sync leaves an unchanged key's lines alone."""
    text = json.dumps(catalog, ensure_ascii=False, indent=2, separators=(",", " : "), sort_keys=True)
    return text + "\n" if newline else text


def specifiers(text: str) -> list[tuple[int | None, str]]:
    """The text's format specifiers in order, as (position, type); `%%` is a literal."""
    return [(int(match.group(1)) if match.group(1) else None, (match.group(2) or "") + match.group(3))
            for match in SPECIFIER.finditer(text.replace("%%", ""))]


def specifiers_match(source: str, value: str) -> bool:
    """Whether `value` formats the same arguments as `source`, in order or positionally."""
    expected = [kind for _, kind in specifiers(source)]
    found = specifiers(value)
    if not any(position for position, _ in found):
        return [kind for _, kind in found] == expected
    positions = [position for position, _ in found]
    if None in positions or sorted(positions) != list(range(1, len(expected) + 1)):
        return False
    return all(expected[position - 1] == kind for position, kind in found)


def leaves(localization: dict, path: str = "") -> list[tuple[str, dict]]:
    """Every string unit of one language's localization, through any variations and substitutions."""
    found = []
    if "stringUnit" in localization:
        found.append((path, localization["stringUnit"]))
    for kind, cases in localization.get("variations", {}).items():
        for case, nested in cases.items():
            found += leaves(nested, f"{path}/{kind}.{case}")
    for name, substitution in localization.get("substitutions", {}).items():
        found += leaves(substitution, f"{path}/substitutions.{name}")
    return found


def with_substitutions(text: str, localization: dict) -> str:
    substitutions = localization.get("substitutions", {})

    def specifier(match: re.Match) -> str:
        substitution = substitutions.get(match.group(2))
        if substitution is None or "formatSpecifier" not in substitution:
            return match.group(0)
        position = f"{match.group(1)}$" if match.group(1) else ""
        return f"%{position}{substitution['formatSpecifier']}"

    return SUBSTITUTION.sub(specifier, text)


def source_text(key: str, entry: dict, source_language: str) -> str:
    """What the key says in the source language: its own value, or the key itself."""
    localization = entry.get("localizations", {}).get(source_language, {})
    units = dict(leaves(localization))
    unit = units.get("") or units.get("/plural.other") or next(iter(units.values()), None)
    return with_substitutions(unit.get("value", key), localization) if unit else key


def translatable(catalog: dict) -> dict[str, dict]:
    return {key: entry for key, entry in catalog["strings"].items()
            if entry.get("shouldTranslate", True) and entry.get("extractionState") != "stale"}


def languages(catalog: dict) -> list[str]:
    source = catalog.get("sourceLanguage", "en")
    return sorted({language for entry in catalog["strings"].values()
                   for language in entry.get("localizations", {})} - {source})


def is_translated(localization: dict | None) -> bool:
    units = leaves(localization or {})
    return bool(units) and all(unit.get("state") == "translated" and unit.get("value") for _, unit in units)


def specifier_errors(catalog: dict, name: str) -> list[str]:
    """Translations that would format different arguments than their source."""
    source_language = catalog.get("sourceLanguage", "en")
    errors = []
    for key, entry in catalog["strings"].items():
        source = source_text(key, entry, source_language)
        for language, localization in entry.get("localizations", {}).items():
            if language == source_language:
                continue
            for path, unit in leaves(localization):
                if "/substitutions." in path:
                    continue
                value = with_substitutions(unit.get("value", ""), localization)
                # A plural case may name its count in words ("once"); every
                # other case formats the source's arguments.
                if path.startswith("/plural.") and not specifiers(value):
                    continue
                if not specifiers_match(source, value):
                    errors.append(f"{name} {language}{path}: {key!r} => {value!r}")
    return errors


def is_plural_or_substitution(entry: dict) -> bool:
    for localization in entry.get("localizations", {}).values():
        if "plural" in localization.get("variations", {}) or localization.get("substitutions"):
            return True
    return False


def stale_errors(catalog: dict, name: str, allowlist: frozenset[str] = frozenset()) -> list[str]:
    errors = []
    for key, entry in sorted(catalog["strings"].items()):
        if entry.get("extractionState") == "stale" and key not in allowlist:
            errors.append(f"{name}: stale key {key!r} is unused; remove it")
    return errors


def plural_errors(catalog: dict, name: str, shipped_languages: list[str] | None = None) -> list[str]:
    targets = shipped_languages if shipped_languages is not None else languages(catalog)
    errors = []
    for key, entry in sorted(translatable(catalog).items()):
        if not is_plural_or_substitution(entry):
            continue
        for language in targets:
            if not is_translated(entry.get("localizations", {}).get(language)):
                errors.append(
                    f"{name} {language}: plural/count key {key!r} is not translated; "
                    "count keys must ship in every language"
                )
    return errors


def edge_whitespace(text: str) -> tuple[str, str]:
    leading = text[: len(text) - len(text.lstrip())]
    trailing = text[len(text.rstrip()) :]
    return leading, trailing


def whitespace_matches(source: str, value: str) -> bool:
    src_lead, src_trail = edge_whitespace(source)
    val_lead, val_trail = edge_whitespace(value)
    lead_ok = val_lead == src_lead or (
        src_lead == " " and val_lead == "" and bool(value) and value[0] in FULLWIDTH_LEADING_PUNCT
    )
    trail_ok = val_trail == src_trail or (
        src_trail == " " and val_trail == "" and bool(value) and value[-1] in FULLWIDTH_TRAILING_PUNCT
    )
    return lead_ok and trail_ok


def whitespace_errors(catalog: dict, name: str) -> list[str]:
    source_language = catalog.get("sourceLanguage", "en")
    errors = []
    for key, entry in sorted(translatable(catalog).items()):
        source = source_text(key, entry, source_language)
        for language, localization in sorted(entry.get("localizations", {}).items()):
            if language == source_language:
                continue
            for path, unit in leaves(localization):
                if "/substitutions." in path or unit.get("state") != "translated":
                    continue
                value = unit.get("value", "")
                if not value:
                    continue
                if not whitespace_matches(source, value):
                    errors.append(
                        f"{name} {language}{path}: leading/trailing whitespace differs for {key!r} => {value!r}"
                    )
    return errors


def check(
    root: Path = ROOT,
    list_language: str | None = None,
    out=sys.stdout,
    fail_on_known_stale: bool = False,
) -> int:
    localizable, _ = load(root / LOCALIZABLE)
    info_plist, _ = load(root / INFO_PLIST)
    stale_allowlist = frozenset() if fail_on_known_stale else KNOWN_STALE_KEYS
    all_languages = sorted(set(languages(info_plist)) | set(languages(localizable)))
    errors = specifier_errors(localizable, LOCALIZABLE.name) + specifier_errors(info_plist, INFO_PLIST.name)
    errors += stale_errors(localizable, LOCALIZABLE.name, allowlist=stale_allowlist)
    errors += stale_errors(info_plist, INFO_PLIST.name)
    errors += plural_errors(localizable, LOCALIZABLE.name)
    errors += plural_errors(info_plist, INFO_PLIST.name, shipped_languages=all_languages)
    errors += whitespace_errors(localizable, LOCALIZABLE.name)
    errors += whitespace_errors(info_plist, INFO_PLIST.name)
    errors += extension_catalog_errors(localizable, root)

    keys = translatable(localizable)
    stale = sum(1 for entry in localizable["strings"].values() if entry.get("extractionState") == "stale")
    print(f"{LOCALIZABLE.name}: {len(keys)} keys to translate"
          + (f", {stale} stale (no code uses them; remove them)" if stale else ""), file=out)
    for language in languages(localizable):
        missing = sorted(key for key, entry in keys.items()
                         if not is_translated(entry.get("localizations", {}).get(language)))
        note = f", {len(missing)} in English until translated" if missing else ""
        print(f"  {language:<8} {len(keys) - len(missing)} translated{note}", file=out)
        if language == list_language:
            for key in missing:
                print(f"    {key!r}", file=out)

    prompts = {key: entry for key, entry in translatable(info_plist).items() if PERMISSION_PROMPT.match(key)}
    for language in all_languages:
        for key, entry in sorted(prompts.items()):
            if not is_translated(entry.get("localizations", {}).get(language)):
                errors.append(f"{INFO_PLIST.name} {language}: {key} is not translated; "
                              "iOS shows permission prompts in every shipped language")

    for error in errors:
        print(f"error: {error}", file=out)
    return len(errors)


def extension_catalog_errors(main_catalog: dict, root: Path) -> list[str]:
    errors = []
    main_strings = main_catalog.get("strings", {})
    for rel_path in EXTENSION_CATALOGS.values():
        path = root / rel_path
        target_dir = root / rel_path.parent.parent
        if not path.exists() and not target_dir.exists():
            continue
        if not path.exists():
            errors.append(f"{rel_path}: missing extension catalog; run --sync-extensions")
            continue
        ext_catalog, _ = load(path)
        errors.extend(specifier_errors(ext_catalog, str(rel_path)))
        errors.extend(stale_errors(ext_catalog, str(rel_path)))
        errors.extend(whitespace_errors(ext_catalog, str(rel_path)))
        if ext_catalog.get("sourceLanguage") != main_catalog.get("sourceLanguage"):
            errors.append(f"{rel_path}: sourceLanguage differs from {LOCALIZABLE}")
        if ext_catalog.get("version") != main_catalog.get("version"):
            errors.append(f"{rel_path}: version differs from {LOCALIZABLE}")
        ext_strings = ext_catalog.get("strings", {})
        if not ext_strings:
            errors.append(f"{rel_path}: has no strings")
        for key, entry in sorted(ext_strings.items()):
            if key not in main_strings:
                errors.append(f"{rel_path}: key {key!r} is missing from {LOCALIZABLE}")
            elif entry != main_strings[key]:
                errors.append(f"{rel_path}: key {key!r} differs from {LOCALIZABLE}; run --sync-extensions")
    return errors


def stringsdata(derived_data: Path, targets: tuple[str, ...] = CATALOG_TARGETS) -> list[Path]:
    """The `.stringsdata` files a build left for the targets that compile the catalog.

    One outlives its source file in DerivedData, so a file whose source is gone
    is left out; its strings would otherwise never turn stale.
    """
    build = derived_data / "Build" / "Intermediates.noindex"
    found = []
    seen: set[Path] = set()
    for target in targets:
        for pattern in (f"*/*/{target}.build/**/*.stringsdata", f"*/*/{target}-t.build/**/*.stringsdata"):
            for path in sorted(build.glob(pattern)):
                if path in seen:
                    continue
                seen.add(path)
                source = json.loads(path.read_text(encoding="utf-8")).get("source", "")
                if source and Path(source).exists():
                    found.append(path)
    return found


def stringsdata_keys(files: list[Path]) -> list[str]:
    keys: set[str] = set()
    for path in files:
        data = json.loads(path.read_text(encoding="utf-8"))
        for item in data.get("tables", {}).get("Localizable", []):
            key = item.get("key")
            if key is not None:
                keys.add(key)
    return sorted(keys)


def sync_extensions(root: Path = ROOT, derived_data: Path | None = None, out=sys.stdout) -> int:
    main_catalog, newline = load(root / LOCALIZABLE)
    main_strings = main_catalog["strings"]
    for target, rel_path in EXTENSION_CATALOGS.items():
        path = root / rel_path
        target_dir = root / rel_path.parent.parent
        if not path.exists() and not target_dir.exists():
            continue
        if derived_data is not None:
            target_files = stringsdata(derived_data, targets=(target,))
            if not target_files:
                print(f"error: no .stringsdata for {target} under {derived_data}; build the app first", file=out)
                return 1
            keys = stringsdata_keys(target_files)
        else:
            if not path.exists():
                print(f"error: {rel_path} does not exist; pass a DerivedData path to generate it", file=out)
                return 1
            existing, _ = load(path)
            keys = sorted(existing.get("strings", {}).keys())
        missing = [key for key in keys if key not in main_strings]
        if missing:
            print(f"error: {rel_path}: keys missing from {LOCALIZABLE}: {missing}", file=out)
            return 1
        scoped = {
            "sourceLanguage": main_catalog["sourceLanguage"],
            "strings": {key: main_strings[key] for key in keys},
            "version": main_catalog["version"],
        }
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(dump(scoped, newline), encoding="utf-8")
        print(f"{rel_path}: synced {len(keys)} keys", file=out)
    return 0


def sync(derived_data: Path, root: Path = ROOT, out=sys.stdout, run=subprocess.run) -> int:
    """Sync Localizable.xcstrings with the build's strings as Xcode does; return 1 on failure.

    `xcstringstool sync` adds the keys code uses, marks the rest stale, copies
    comments and default values, and marks a translation `needs_review` when
    its English changes. The file then keeps the repository's formatting.
    """
    files = stringsdata(derived_data)
    if not files:
        print(f"error: no .stringsdata for {', '.join(CATALOG_TARGETS)} under {derived_data}; "
              "build the app first", file=out)
        return 1
    path = root / LOCALIZABLE
    before, newline = load(path)
    command = ["xcrun", "xcstringstool", "sync", str(path)]
    for file in files:
        command += ["--stringsdata", str(file)]
    try:
        result = run(command, capture_output=True, text=True)
    except FileNotFoundError:
        print("error: xcrun not found; the sync needs Xcode", file=out)
        return 1
    if result.returncode != 0:
        path.write_text(dump(before, newline), encoding="utf-8")
        print(f"error: xcstringstool sync failed: {result.stderr.strip()}", file=out)
        return 1
    after, _ = load(path)
    path.write_text(dump(after, newline), encoding="utf-8")

    old, new = before["strings"], after["strings"]
    def state(entry: dict | None) -> str | None:
        return (entry or {}).get("extractionState")
    report = (
        ("added", [key for key in new if key not in old]),
        ("stale (delete them once no code needs them)",
         [key for key in new if state(new[key]) == "stale" and state(old.get(key)) != "stale"]),
        ("in use again", [key for key in new if state(old.get(key)) == "stale" and state(new[key]) != "stale"]),
        ("changed", [key for key in new if key in old and new[key] != old[key]
                     and (state(new[key]) == "stale") == (state(old[key]) == "stale")]),
    )
    for label, keys in report:
        print(f"{len(keys)} {label}", file=out)
        for key in sorted(keys):
            print(f"  {key!r}", file=out)
    if sync_extensions(root=root, derived_data=derived_data, out=out):
        return 1
    return 0


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--list", metavar="LANGUAGE", help="also list the language's untranslated keys")
    parser.add_argument("--sync", metavar="DERIVED_DATA", type=Path,
                        help="first sync Localizable.xcstrings with this DerivedData's last build")
    parser.add_argument("--sync-extensions", nargs="?", const="", default=None, metavar="DERIVED_DATA",
                        help="sync extension Localizable.xcstrings from the main catalog")
    parser.add_argument("--strict-stale", action="store_true",
                        help="fail on all stale keys, including pre-existing allowlisted ones")
    arguments = parser.parse_args(argv)
    if arguments.sync is not None and sync(arguments.sync):
        return 1
    if arguments.sync is None and arguments.sync_extensions is not None:
        derived = Path(arguments.sync_extensions) if arguments.sync_extensions else None
        if sync_extensions(derived_data=derived):
            return 1
    return 1 if check(list_language=arguments.list, fail_on_known_stale=arguments.strict_stale) else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
