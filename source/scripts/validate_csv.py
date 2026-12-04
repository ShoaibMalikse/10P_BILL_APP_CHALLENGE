#!/usr/bin/env python
"""validate_csv.py - check the two submission CSVs against the organisers' templates.

Usage:
    python -I source/scripts/validate_csv.py <level1.csv> <level2.csv> <level1_template.csv> <level2_template.csv>

Checks (each prints PASS/FAIL, exit code 1 when any FAIL):
  * files are strict UTF-8, header equals the template header
  * row counts equal the template's; bill_id / question_id / question are byte-exact
    and in template order
  * no empty cell anywhere
  * Level 1 JSON: one line, parses, exactly the 18 keys in order, numeric fields are
    number or null, dates / month well formed, charge and tax type enums (brief 1.1)
  * Level 2 answers: non-empty, no raw ORA- text
  * CSV round trip: parse -> RFC-4180 write -> parse gives identical rows

Standard library only (Python 3.8+).
"""
import csv
import datetime
import io
import json
import re
import sys

L1_KEYS = [
    "provider", "tariff", "sanctioned_load_kw", "bill_month", "reading_date",
    "issue_date", "due_date", "previous_reading", "current_reading", "units_consumed",
    "charges", "total_charges", "taxes", "total_taxes", "current_bill", "arrears",
    "payable_within_due_date", "payable_after_due_date",
]
NUMERIC_KEYS = [
    "sanctioned_load_kw", "previous_reading", "current_reading", "units_consumed",
    "total_charges", "total_taxes", "current_bill", "arrears",
    "payable_within_due_date", "payable_after_due_date",
]
DATE_KEYS = ["reading_date", "issue_date", "due_date"]
PROVIDERS = {"KE", "LESCO", "IESCO"}
CHARGE_TYPES = {"energy", "fixed", "fpa", "quarterly_adjustment", "surcharge",
                "meter_rent", "subsidy", "other"}
TAX_TYPES = {"gst", "electricity_duty", "income_tax", "municipal_tax", "other_tax"}
L1_HEADER = ["bill_id", "json"]
L2_HEADER = ["bill_id", "question_id", "question", "answer"]


class Result:
    def __init__(self):
        self.rows = []  # (name, ok, detail)

    def add(self, name, ok, detail=""):
        self.rows.append((name, bool(ok), detail))

    @property
    def ok(self):
        return all(r[1] for r in self.rows)


def is_number(v):
    return isinstance(v, (int, float)) and not isinstance(v, bool)


def read_csv(path, res, label):
    """Return list of rows (lists) or None. Registers the UTF-8 check."""
    try:
        with open(path, "rb") as fh:
            raw = fh.read()
    except OSError as exc:
        res.add(label + ": file readable", False, str(exc))
        return None
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError as exc:
        res.add(label + ": strict UTF-8", False, "byte %d: %s" % (exc.start, exc.reason))
        return None
    bom = text.startswith("﻿")
    if bom:
        text = text[1:]
    res.add(label + ": strict UTF-8", True, "BOM present (tolerated)" if bom else "")
    try:
        rows = list(csv.reader(io.StringIO(text, newline=""), strict=True))
    except csv.Error as exc:
        res.add(label + ": RFC-4180 parse", False, str(exc))
        return None
    rows = [r for r in rows if r]  # ignore blank trailing lines
    return rows


def parse_ordered(text):
    def hook(pairs):
        keys = [k for k, _ in pairs]
        if len(set(keys)) != len(keys):
            raise ValueError("duplicate key")
        return _OrderedKeys(pairs)
    return json.loads(text, object_pairs_hook=hook)


class _OrderedKeys(dict):
    """dict that remembers the key order seen in the source text."""
    def __init__(self, pairs):
        super().__init__(pairs)
        self.order = [k for k, _ in pairs]


def check_date(s, fmt):
    try:
        datetime.datetime.strptime(s, fmt)
        return re.fullmatch(r"\d{4}-\d{2}(-\d{2})?", s) is not None
    except (ValueError, TypeError):
        return False


def check_l1_json(text):
    """Return a list of problems for one Level 1 json cell."""
    probs = []
    if "\n" in text or "\r" in text:
        probs.append("JSON is not on one line")
    try:
        obj = parse_ordered(text)
    except ValueError as exc:
        return probs + ["does not parse: %s" % exc]
    if not isinstance(obj, _OrderedKeys):
        return probs + ["top level is not an object"]
    if obj.order != L1_KEYS:
        missing = [k for k in L1_KEYS if k not in obj]
        extra = [k for k in obj.order if k not in L1_KEYS]
        if missing or extra:
            probs.append("keys: missing %s extra %s" % (missing, extra))
        else:
            probs.append("keys are not in the required order")
        return probs
    for k in NUMERIC_KEYS:
        v = obj[k]
        if v is not None and not is_number(v):
            probs.append("%s must be number or null, got %s" % (k, type(v).__name__))
    if obj["provider"] is not None and obj["provider"] not in PROVIDERS:
        probs.append("provider %r not in %s" % (obj["provider"], sorted(PROVIDERS)))
    if obj["tariff"] is not None and not isinstance(obj["tariff"], str):
        probs.append("tariff must be string or null")
    bm = obj["bill_month"]
    if bm is not None and not (isinstance(bm, str) and re.fullmatch(r"\d{4}-\d{2}", bm)
                               and check_date(bm, "%Y-%m")):
        probs.append("bill_month %r is not YYYY-MM" % (bm,))
    for k in DATE_KEYS:
        v = obj[k]
        if v is not None and not (isinstance(v, str) and re.fullmatch(r"\d{4}-\d{2}-\d{2}", v)
                                  and check_date(v, "%Y-%m-%d")):
            probs.append("%s %r is not YYYY-MM-DD" % (k, v))
    for key, enum in (("charges", CHARGE_TYPES), ("taxes", TAX_TYPES)):
        lst = obj[key]
        if not isinstance(lst, list):
            probs.append("%s must be an array" % key)
            continue
        for i, it in enumerate(lst):
            if not isinstance(it, _OrderedKeys) or it.order != ["type", "amount"]:
                probs.append("%s[%d] must be {\"type\",\"amount\"}" % (key, i))
                continue
            if it["type"] not in enum:
                probs.append("%s[%d].type %r not in enum" % (key, i, it["type"]))
            if not is_number(it["amount"]):
                probs.append("%s[%d].amount must be a number" % (key, i))
    return probs


def compare_to_template(res, label, out, tpl, header, key_cols):
    """Header, row count, byte-exact key columns and order."""
    if out is None or tpl is None:
        return
    res.add(label + ": header", out[:1] == [header], "expected %s, got %s" % (header, out[:1]))
    if tpl[:1] != [header]:
        res.add(label + ": template header", False, "template header is %s" % tpl[:1])
    o, t = out[1:], tpl[1:]
    res.add(label + ": row count", len(o) == len(t), "%d rows, template has %d" % (len(o), len(t)))
    bad_w = [i + 2 for i, r in enumerate(o) if len(r) != len(header)]
    res.add(label + ": column count per row", not bad_w,
            "rows with wrong column count: %s" % bad_w[:10] if bad_w else "")
    bad = []
    for i, (ro, rt) in enumerate(zip(o, t)):
        for c in key_cols:
            if c < len(ro) and c < len(rt) and ro[c] != rt[c]:
                bad.append("row %d %s" % (i + 2, header[c]))
                break
        else:
            if len(ro) <= max(key_cols):
                bad.append("row %d short" % (i + 2))
    res.add(label + ": keys byte-exact + order (" + ",".join(header[c] for c in key_cols) + ")",
            not bad and len(o) == len(t), "; ".join(bad[:8]))


def empty_cells(res, label, rows):
    if rows is None:
        return
    empties = []
    for i, r in enumerate(rows[1:], start=2):
        for j, c in enumerate(r):
            if c.strip() == "":
                empties.append("row %d col %d" % (i, j + 1))
    res.add(label + ": no empty cells", not empties,
            "%d empty: %s%s" % (len(empties), ", ".join(empties[:6]), " ..." if len(empties) > 6 else "")
            if empties else "")


def round_trip(res, label, rows):
    if rows is None:
        return
    buf = io.StringIO(newline="")
    csv.writer(buf, lineterminator="\r\n", quoting=csv.QUOTE_MINIMAL).writerows(rows)
    again = [r for r in csv.reader(io.StringIO(buf.getvalue(), newline="")) if r]
    res.add(label + ": CSV round trip", again == rows)


def main(argv):
    if len(argv) != 5:
        sys.stderr.write(__doc__)
        return 2
    l1_path, l2_path, t1_path, t2_path = argv[1:5]
    res = Result()
    l1 = read_csv(l1_path, res, "level1")
    l2 = read_csv(l2_path, res, "level2")
    t1 = read_csv(t1_path, res, "template1")
    t2 = read_csv(t2_path, res, "template2")

    compare_to_template(res, "level1", l1, t1, L1_HEADER, [0])
    compare_to_template(res, "level2", l2, t2, L2_HEADER, [0, 1, 2])
    empty_cells(res, "level1", l1)
    empty_cells(res, "level2", l2)

    if l1 is not None:
        probs = []
        for i, r in enumerate(l1[1:], start=2):
            if len(r) >= 2 and r[1].strip():
                for p in check_l1_json(r[1]):
                    probs.append("%s: %s" % (r[0], p))
        res.add("level1: JSON contract (18 keys in order, types, enums)", not probs,
                "; ".join(probs[:6]) + (" ..." if len(probs) > 6 else ""))
    if l2 is not None:
        leaks = [r[0] + "/" + r[1] for r in l2[1:] if len(r) >= 4 and re.search(r"ORA-\d{5}", r[3])]
        res.add("level2: no raw ORA- text in answers", not leaks, ", ".join(leaks[:6]))
    round_trip(res, "level1", l1)
    round_trip(res, "level2", l2)

    width = max(len(r[0]) for r in res.rows)
    print("%-*s  %s" % (width, "CHECK", "RESULT"))
    print("-" * (width + 8))
    for name, ok, detail in res.rows:
        show = detail if (detail and (not ok or "tolerated" in detail)) else ""
        print("%-*s  %s%s" % (width, name, "PASS" if ok else "FAIL", "  " + show if show else ""))
    print("-" * (width + 8))
    print("OVERALL: %s (%d/%d checks passed)" % (
        "PASS" if res.ok else "FAIL", sum(1 for r in res.rows if r[1]), len(res.rows)))
    return 0 if res.ok else 1


if __name__ == "__main__":
    try:
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    except AttributeError:
        pass
    sys.exit(main(sys.argv))
