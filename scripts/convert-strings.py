#!/usr/bin/env python3
"""Convert the Android app's strings.xml files into a candidate iOS String Catalog.

Keys stay the Android resource names so the two apps can be kept in step. Pass the Android app's
resource directory (the one holding values/, values-de/, ...), from a checkout of the Android repo:
    python3 scripts/convert-strings.py <android-checkout>/app/src/main/res
Review build/localization/Localizable.xcstrings before merging changes into the iOS catalog.
"""
import json
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

if len(sys.argv) != 2:
    sys.exit("usage: convert-strings.py <android-res-dir>\n"
             "  e.g. python3 scripts/convert-strings.py ../BitChord/app/src/main/res")
ROOT = Path(__file__).resolve().parents[1]
RES = Path(sys.argv[1])
OUT_CATALOG = ROOT / "build/localization/Localizable.xcstrings"
# Android resource qualifier -> iOS localization identifier.
LOCALES = {"values": "en", "values-de": "de", "values-es": "es", "values-fr": "fr", "values-he": "he",
           "values-hi": "hi", "values-id": "id", "values-it": "it", "values-ja": "ja", "values-pl": "pl",
           "values-pt": "pt", "values-ru": "ru", "values-th": "th", "values-tr": "tr", "values-vi": "vi",
           "values-zh": "zh-Hans"}
SPEC = re.compile(r"%(?:(\d+)\$)?([-#+ 0,(]*\d*(?:\.\d+)?)([sdf])")

def text_of(el):
    # Flatten inline markup (<b>, <xliff:g>) to its text; Android escapes to literal characters.
    s = "".join(el.itertext())
    s = s.replace("\\'", "'").replace('\\"', '"').replace("\\n", "\n").replace("\\t", "\t").replace("\\@", "@").replace("\\?", "?")
    if len(s) >= 2 and s[0] == s[-1] == '"':
        s = s[1:-1]
    return s

def specs(s):
    return [(m.group(1), m.group(3)) for m in SPEC.finditer(s)]

def to_ios(s):
    def repl(m):
        pos, flags, conv = m.group(1), m.group(2), m.group(3)
        head = f"%{pos}$" if pos else "%"
        return head + flags + {"s": "@", "d": "lld", "f": "f"}[conv]
    return SPEC.sub(repl, s)

def load(qualifier):
    path = RES / qualifier / "strings.xml"
    tree = ET.parse(path)
    strings, plurals = {}, {}
    for el in tree.getroot():
        name = el.get("name")
        if el.tag == "string":
            strings[name] = text_of(el)
        elif el.tag == "plurals":
            plurals[name] = {item.get("quantity"): text_of(item) for item in el.findall("item")}
    return strings, plurals

def unit(value):
    return {"stringUnit": {"state": "translated", "value": value}}

base_strings, base_plurals = load("values")
catalog = {"sourceLanguage": "en", "strings": {}, "version": "1.0"}
per_locale = {loc: load(q) for q, loc in LOCALES.items()}

for key, en in base_strings.items():
    has_args = bool(specs(en))
    locs = {}
    for loc, (strings, _) in per_locale.items():
        v = strings.get(key)
        if v is None:
            continue
        locs[loc] = unit(to_ios(v) if has_args else v)
    catalog["strings"][key] = {"extractionState": "manual", "localizations": locs}

def formats_text(forms):
    """Plurals whose forms print a pre-formatted count (%1$s) rather than the number itself."""
    return any(conv == "s" for v in forms.values() for _, conv in specs(v))

for key, en_forms in base_plurals.items():
    locs = {}
    text_count = formats_text(en_forms)
    for loc, (_, plurals) in per_locale.items():
        forms = plurals.get(key)
        if not forms:
            continue
        if not text_count:
            locs[loc] = {"variations": {"plural": {q: unit(to_ios(v)) for q, v in forms.items()}}}
        elif len(forms) == 1:
            # Languages without plural forms (th, ja, zh...): one string, the count argument goes unused.
            locs[loc] = unit(to_ios(next(iter(forms.values()))))
        else:
            # The text count is argument 1; plural selection keys on the numeric count, argument 2.
            locs[loc] = {"stringUnit": {"state": "translated", "value": "%#@count@"},
                         "substitutions": {"count": {"argNum": 2, "formatSpecifier": "lld",
                                                     "variations": {"plural": {q: unit(to_ios(v)) for q, v in forms.items()}}}}}
    catalog["strings"][key] = {"extractionState": "manual", "localizations": locs}

OUT_CATALOG.parent.mkdir(parents=True, exist_ok=True)
OUT_CATALOG.write_text(json.dumps(catalog, ensure_ascii=False, indent=2, sort_keys=True) + "\n", encoding="utf-8")
print(f"{OUT_CATALOG} ({len(base_strings)} strings, {len(base_plurals)} plurals, {len(LOCALES)} locales)")
