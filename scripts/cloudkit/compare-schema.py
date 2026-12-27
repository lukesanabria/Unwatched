#!/usr/bin/env python3
"""Compare two CloudKit schema files (.ckdb) by meaning.

    compare-schema.py EXPECTED ACTUAL

Each record type becomes a set of fields (name, type, index attributes) and grants, so the order of
record types, fields and attributes, blank lines, indentation and quoting don't count. Prints what
differs, record type by record type.

Exit status: 0 the same (also when only order or formatting differs, which it says), 1 they
differ, 2 a file is missing, empty or can't be read as a schema.
"""
import re
import sys


def fail(message):
    print(f"error: {message}")
    sys.exit(2)


def strip_comments(text):
    out, quote = [], False
    i = 0
    while i < len(text):
        c = text[i]
        if c == '"':
            quote = not quote
        if not quote and text.startswith("//", i):
            while i < len(text) and text[i] != "\n":
                i += 1
            continue
        out.append(c)
        i += 1
    return "".join(out)


def split_top(body, sep):
    """Split on sep outside quotes and brackets."""
    parts, depth, quote, cur = [], 0, False, []
    for c in body:
        if c == '"':
            quote = not quote
        elif not quote and c in "(<":
            depth += 1
        elif not quote and c in ")>":
            depth -= 1
        if c == sep and depth == 0 and not quote:
            parts.append("".join(cur))
            cur = []
        else:
            cur.append(c)
    parts.append("".join(cur))
    return [p.strip() for p in parts if p.strip()]


def words(text):
    return [w.strip('"') for w in text.split()]


def parse(path):
    try:
        with open(path, encoding="utf-8") as f:
            text = f.read()
    except OSError as e:
        fail(f"can't read {path}: {e.strerror}")
    if not text.strip():
        fail(f"{path} is empty")
    text = strip_comments(text)
    if not re.match(r"\s*DEFINE\s+SCHEMA\b", text):
        fail(f"{path} doesn't start with DEFINE SCHEMA")
    text = re.sub(r"^\s*DEFINE\s+SCHEMA\b", "", text)

    types, other = {}, set()
    for statement in split_top(text, ";"):
        m = re.match(r'RECORD\s+TYPE\s+("?[^\s(]+"?)\s*\((.*)\)\s*$', statement, re.S)
        if not m:
            other.add(" ".join(words(statement)))
            continue
        name = m.group(1).strip('"')
        if name in types:
            fail(f"{path} defines record type {name} twice")
        fields, grants = {}, set()
        for item in split_top(m.group(2), ","):
            w = words(item)
            if w[0].upper() == "GRANT":
                grants.add(" ".join(w))
            elif len(w) >= 2:
                if w[0] in fields:
                    fail(f"{path}: {name} has field {w[0]} twice")
                fields[w[0]] = (w[1], frozenset(a.upper() for a in w[2:]))
            else:
                fail(f"{path}: can't read '{item}' in {name}")
        types[name] = (fields, grants)
    if not types:
        fail(f"{path} has no record types")
    return text, types, other


def describe(field):
    kind, attrs = field
    return " ".join([kind] + sorted(attrs))


def main():
    if len(sys.argv) != 3:
        fail("usage: compare-schema.py EXPECTED ACTUAL")
    expected_path, actual_path = sys.argv[1], sys.argv[2]
    exp_raw, expected, exp_other = parse(expected_path)
    act_raw, actual, act_other = parse(actual_path)

    problems = []
    for name in sorted(set(expected) - set(actual)):
        problems.append(f"record type {name}: missing from {actual_path}")
    for name in sorted(set(actual) - set(expected)):
        problems.append(f"record type {name}: only in {actual_path}")
    for name in sorted(set(expected) & set(actual)):
        ef, eg = expected[name]
        af, ag = actual[name]
        for field in sorted(set(ef) - set(af)):
            problems.append(f"{name}.{field}: missing ({describe(ef[field])})")
        for field in sorted(set(af) - set(ef)):
            problems.append(f"{name}.{field}: extra ({describe(af[field])})")
        for field in sorted(set(ef) & set(af)):
            if ef[field][0] != af[field][0]:
                problems.append(f"{name}.{field}: type {ef[field][0]} expected, {af[field][0]} found")
            elif ef[field][1] != af[field][1]:
                problems.append(f"{name}.{field}: indexes '{describe(ef[field])}' expected, '{describe(af[field])}' found")
        for grant in sorted(eg - ag):
            problems.append(f"{name}: missing {grant}")
        for grant in sorted(ag - eg):
            problems.append(f"{name}: extra {grant}")
    for s in sorted(exp_other - act_other):
        problems.append(f"statement missing: {s}")
    for s in sorted(act_other - exp_other):
        problems.append(f"extra statement: {s}")

    fields = sum(len(f) for f, _ in expected.values())
    if problems:
        print(f"DIFFERENT: {len(problems)} difference(s):")
        for p in problems:
            print(f"  - {p}")
        sys.exit(1)
    with open(expected_path, encoding="utf-8") as f:
        exp_bytes = f.read()
    with open(actual_path, encoding="utf-8") as f:
        act_bytes = f.read()
    if exp_bytes == act_bytes:
        print(f"MATCH: identical, byte for byte ({len(expected)} record types, {fields} fields).")
    else:
        print(f"MATCH: same record types, fields, types, indexes and grants ({len(expected)} record types, "
              f"{fields} fields); only order, whitespace or quoting differs.")
    sys.exit(0)


if __name__ == "__main__":
    main()
