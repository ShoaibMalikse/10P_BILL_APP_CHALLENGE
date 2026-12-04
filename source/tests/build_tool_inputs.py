"""
build_tool_inputs.py -- synthetic record_bill tool inputs from the training fixtures (no LLM).

Converts each source/tests/fixtures/<BILL>.json (hand-checked ground truth of a
TRAINING bill) into a plausible `record_bill` tool_input that conforms to
source/prompts/record_bill.tool.json. The *_text / printed_text fields hold
printed-style strings ("38,209CR", "Rs. 3,430.24", "21st Apr 2026", "39411 / 2")
so that BD_EXTRACT's re-parsing with BD_PARSE is genuinely exercised.

Outputs (in source/tests/tool_inputs/):
  <BILL>.json            the tool input (pretty-printed)
  run_extract_test.sql   SQLcl script: loads every tool input + expected Level 1
                         with chunked to_clob(q'~...~') and runs BD_TEST_EXTRACT

Every output is checked against the tool's input_schema with a minimal
validator (required keys, types, enums, additionalProperties:false).

Usage (stdlib only):  python -I source/tests/build_tool_inputs.py
Then:                 ./source/scripts/sql.ps1 -File source/tests/tool_inputs/run_extract_test.sql
"""
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
FIXTURES = os.path.join(ROOT, "source", "tests", "fixtures")
OUT_DIR = os.path.join(ROOT, "source", "tests", "tool_inputs")
SCHEMA = os.path.join(ROOT, "source", "prompts", "record_bill.tool.json")

MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
MONTHS_LONG = ["January", "February", "March", "April", "May", "June", "July",
               "August", "September", "October", "November", "December"]

SCALARS = ["provider", "tariff", "sanctioned_load_kw", "bill_month", "reading_date",
           "issue_date", "due_date", "previous_reading", "current_reading", "units_consumed",
           "total_charges", "total_taxes", "current_bill", "arrears",
           "payable_within_due_date", "payable_after_due_date"]


# ----------------------------------------------------------------------------- formatting
def fmt_amount(v, style="plain", prefix=""):
    """Printed-style amount. float -> 2 decimals with commas; int -> commas.
    style 'cr': negatives as '1,234CR'; otherwise a leading minus."""
    if v is None:
        return None
    neg = v < 0
    a = abs(v)
    body = "{:,.2f}".format(a) if isinstance(a, float) else "{:,}".format(a)
    if neg:
        return prefix + (body + "CR" if style == "cr" else "-" + body)
    return prefix + body


def num_text(v):
    if v is None:
        return None
    return str(v)


def ordinal(d):
    if 11 <= d % 100 <= 13:
        return "%dth" % d
    return "%d%s" % (d, {1: "st", 2: "nd", 3: "rd"}.get(d % 10, "th"))


def ymd(s):
    y, m, d = (int(x) for x in s.split("-"))
    return y, m, d


def date_text(iso, fmt):
    if iso is None:
        return None
    y, m, d = ymd(iso)
    if fmt == "ke_dash2":      # 03-Apr-26
        return "%02d-%s-%02d" % (d, MONTHS[m - 1], y % 100)
    if fmt == "ke_dash4":      # 07-Apr-2026
        return "%02d-%s-%d" % (d, MONTHS[m - 1], y)
    if fmt == "ke_ordinal":    # 21st Apr 2026
        return "%s %s %d" % (ordinal(d), MONTHS[m - 1], y)
    if fmt == "navy":          # 25 SEP 26
        return "%02d %s %02d" % (d, MONTHS[m - 1].upper(), y % 100)
    raise ValueError(fmt)


def month_text(ym, fmt):
    if ym is None:
        return None
    y, m = (int(x) for x in ym.split("-"))
    if fmt == "ke":            # Apr-26
        return "%s-%02d" % (MONTHS[m - 1], y % 100)
    if fmt == "navy":          # SEP 26
        return "%s %02d" % (MONTHS[m - 1].upper(), y % 100)
    if fmt == "long":          # July 26 (translated Urdu month + yy)
        return "%s %02d" % (MONTHS_LONG[m - 1], y % 100)
    raise ValueError(fmt)


# ----------------------------------------------------------------------------- builders
def field(value, printed, evidence, confidence="high", null_reason=None):
    if value is None and null_reason is None:
        null_reason = "not_printed"
    if value is not None:
        null_reason = None
    return {"value": value, "printed_text": printed, "evidence": evidence,
            "confidence": confidence, "null_reason": null_reason}


def conf_of(fx, key, default="high"):
    return fx.get("_confidence", {}).get(key, default)


def build(fx):
    code = fx["bill_code"]
    fam = fx["layout_family"]
    l1 = fx["level1"]
    ke = fam == "A"
    net_meter = bool(fx.get("net_metering_evidence"))
    multi = len(fx.get("meter_registers", [])) > 1
    money_style = "cr" if fam == "E" else "plain"

    # ---- scalar fields -------------------------------------------------------
    F = {}
    prov_print = {"KE": "K-Electric", "IESCO": "IESCO", "LESCO": "LESCO"}[l1["provider"]]
    F["provider"] = field(l1["provider"], prov_print, "Header logo: " + prov_print)
    region = "Customer Information" if ke else "CONSUMER DETAIL"
    F["tariff"] = field(l1["tariff"], l1["tariff"], "%s > Tariff: %s" % (region, l1["tariff"]),
                        conf_of(fx, "tariff"))
    sl = l1["sanctioned_load_kw"]
    sl_txt = (str(sl) if ke else "%s KW" % sl) if sl is not None else None
    F["sanctioned_load_kw"] = field(sl, sl_txt, "%s > %s: %s" % (region, "Sanc Load" if ke else "SAN LOAD", sl_txt))

    bm = month_text(l1["bill_month"], "ke" if ke else "navy")
    F["bill_month"] = field(l1["bill_month"], bm, ("Header > Bill Month: " if ke else "BILL MONTH box > BILL MONTH: ") + bm)
    if ke:
        rd = date_text(l1["reading_date"], "ke_dash2")
        isd = date_text(l1["issue_date"], "ke_dash4")
        dd = date_text(l1["due_date"], "ke_ordinal")
        F["reading_date"] = field(l1["reading_date"], rd, "Bill Calculation header > Reading Date: " + rd)
        F["issue_date"] = field(l1["issue_date"], isd, "Header > Issue Date: " + isd)
        F["due_date"] = field(l1["due_date"], dd, "Due Date tile: " + dd)
    else:
        for k, lab in (("reading_date", "READING DATE"), ("issue_date", "ISSUE DATE"), ("due_date", "DUE DATE")):
            t = date_text(l1[k], "navy")
            F[k] = field(l1[k], t, "BILL MONTH box > %s: %s" % (lab, t))

    for k, lab in (("previous_reading", "Previous Reading"), ("current_reading", "Current Reading")):
        v = l1[k]
        if v is None and multi:
            F[k] = field(None, None, "Meter rows: %d registers printed" % len(fx["meter_registers"]),
                         "high", "multiple_registers")
        else:
            F[k] = field(v, num_text(v), "Meter > %s: %s" % (lab, num_text(v)))
    uc = l1["units_consumed"]
    if uc is None:
        F["units_consumed"] = field(None, None, "No single billed-units figure printed",
                                    conf_of(fx, "units_consumed"), "not_printed")
    else:
        t = ("%s units" % uc) if ke else str(uc)
        F["units_consumed"] = field(uc, t, ("Current Month tile: " if ke else "METER INFO > UNITS: ") + t,
                                    conf_of(fx, "units_consumed"))

    if ke:
        t = fmt_amount(l1["total_charges"])
        F["total_charges"] = field(l1["total_charges"], t, "Bill Calculation > Electricity Charges: %s" % t)
    else:
        F["total_charges"] = field(None, None, "No printed charges subtotal matching the charge lines",
                                   "high", "not_printed")
    t = fmt_amount(l1["total_taxes"], money_style)
    F["total_taxes"] = field(l1["total_taxes"], t,
                             ("Bill Calculation > Taxes and Duties: " if ke else "BILL CHARGES BREAKDOWN > Taxes: ") + t,
                             conf_of(fx, "total_taxes"))
    t = fmt_amount(l1["current_bill"], money_style, "Rs. " if ke else "")
    F["current_bill"] = field(l1["current_bill"], t,
                              ("Electricity Charges for current month: " if ke else "BILL CHARGES BREAKDOWN > Current Bill: ") + t)
    arr = l1["arrears"]
    if arr is not None and fam == "E" and code == "LESCO_0006":
        arr_t = "%d / 2" % arr          # arrears with an age suffix (design decision 6)
    else:
        arr_t = fmt_amount(arr, "plain", "Rs. " if ke else "")
    F["arrears"] = field(arr, arr_t, ("Previous Dues tile: " if ke else "Right column > Arrears: ") + str(arr_t),
                         conf_of(fx, "arrears"))
    pw = l1["payable_within_due_date"]
    pw_t = fmt_amount(pw, money_style, "Rs. " if ke else "")
    F["payable_within_due_date"] = field(pw, pw_t, ("Amount Due tile: " if ke else "PAYABLE WITHIN DUE DATE: ") + pw_t,
                                         conf_of(fx, "payable_within_due_date"))
    pa = l1["payable_after_due_date"]
    if pa is None:
        F["payable_after_due_date"] = field(None, "NOT TO BE PAID", "PAYABLE AFTER DUE DATE: NOT TO BE PAID",
                                            conf_of(fx, "payable_after_due_date"), "not_printed")
    else:
        pa_t = fmt_amount(pa, money_style, "Rs. " if ke else "")
        F["payable_after_due_date"] = field(pa, pa_t, ("Amount Payable after due date: " if ke else "PAYABLE AFTER DUE DATE (After): ") + pa_t,
                                            conf_of(fx, "payable_after_due_date"))

    # ---- meter registers -----------------------------------------------------
    regs = []
    for i, r in enumerate(fx.get("meter_registers", []), 1):
        nm = r["name"]
        regs.append({"name": nm if ke else "row %d" % i if multi else nm,
                     "mf": None if ke else 1,
                     "previous_text": num_text(r["previous"]), "previous": r["previous"],
                     "current_text": num_text(r["current"]), "current": r["current"],
                     "units_text": num_text(r["units"]), "units": r["units"],
                     "mdi": r["mdi"], "confidence": "high"})

    # ---- charge lines --------------------------------------------------------
    fpa = fx.get("fpa_reference") or {}
    charge_lines = []
    seq = 0
    energy_no = 0
    ke_energy_labels = (["Variable Off Peak", "Variable Peak"] if code == "KESC_0004"
                        else ["Variable Upto 100 Units (Protected)", "Variable Upto 200 Units (Protected)"])
    qta_no = 0
    for c in l1["charges"]:
        seq += 1
        typ, amt = c["type"], c["amount"]
        units = rate = None
        if ke:
            if typ == "fixed":
                lab = "Fixed Charges"
            elif typ == "energy":
                lab = ke_energy_labels[min(energy_no, 1)]
                energy_no += 1
            elif typ == "quarterly_adjustment":
                qta_no += 1
                lab = "Uniform Quarterly Adjustment"
            elif typ == "fpa":
                lab = "FCA :" + month_text(fpa.get("month"), "ke")
                units, rate = fpa.get("units"), fpa.get("rate")
            elif typ == "surcharge":
                lab = "Additional Surcharge (PHL)"
            else:
                lab = typ
            section = "Bill Calculation"
            amt_t = fmt_amount(amt)
        else:
            lab = {"energy": "Total Electricity Charges", "subsidy": "Subsidies", "fpa": "Total FPA"}.get(typ, typ)
            section = "BILL CHARGES BREAKDOWN" if typ != "fpa" else "BILL CHARGES BREAKDOWN (right column)"
            # a subsidy is printed without a sign; the model returns it negative
            amt_t = fmt_amount(abs(amt) if typ == "subsidy" else amt, money_style)
        charge_lines.append({"seq": seq, "printed_label": lab, "section": section, "type": typ,
                             "units": units, "rate": rate, "amount_text": amt_t, "amount": amt,
                             "confidence": conf_of(fx, "charges")})
    if fam == "E":
        # blank / zero lines the model may include; code must drop them from Level 1
        seq += 1
        if code == "LESCO_0005":
            charge_lines.append({"seq": seq, "printed_label": "Subsidies", "section": "BILL CHARGES BREAKDOWN",
                                 "type": "subsidy", "units": None, "rate": None, "amount_text": None,
                                 "amount": None, "confidence": "medium"})
        else:
            charge_lines.append({"seq": seq, "printed_label": "Subsidies", "section": "BILL CHARGES BREAKDOWN",
                                 "type": "subsidy", "units": None, "rate": None, "amount_text": "0",
                                 "amount": 0, "confidence": "high"})

    # ---- tax lines -----------------------------------------------------------
    tax_labels = {"electricity_duty": "Electricity Duty", "gst": "Sales Tax u/s 3(1)",
                  "municipal_tax": "MUCT (KMC)", "income_tax": "Income Tax", "other_tax": "Further Tax"}
    tax_lines = [{"seq": i, "printed_label": tax_labels[t["type"]], "section": "Bill Calculation",
                  "type": t["type"], "amount_text": fmt_amount(t["amount"]), "amount": t["amount"],
                  "confidence": "high"} for i, t in enumerate(l1["taxes"], 1)]

    # ---- summary lines -------------------------------------------------------
    def sl_(label, kind, v, style="plain", prefix=""):
        return {"printed_label": label, "kind": kind, "amount_text": fmt_amount(v, style, prefix),
                "amount": v, "confidence": "high"}
    summ = []
    if ke:
        summ.append(sl_("Electricity Charges", "charges_subtotal", l1["total_charges"]))
        summ.append(sl_("Taxes and Duties", "tax_subtotal", l1["total_taxes"]))
        summ.append(sl_("Electricity Charges for current month", "current_bill", l1["current_bill"]))
        summ.append(sl_("Previous Dues", "previous_dues", l1["arrears"]))
        if net_meter:
            for ev in fx["net_metering_evidence"]:
                m = re.search(r"Net Metering Benefit -?([\d,]+\.\d+)'.*Outstanding Balance -?([\d,]+\.\d+)", ev)
                if m:
                    summ.append(sl_("Net Metering Benefit", "net_metering_benefit", -float(m.group(1).replace(",", ""))))
                    summ.append(sl_("Outstanding Balance", "outstanding_balance", -float(m.group(2).replace(",", ""))))
    else:
        energy = sum(c["amount"] for c in l1["charges"] if c["type"] == "energy")
        subsidy = sum(c["amount"] for c in l1["charges"] if c["type"] == "subsidy")
        fpa_amt = sum(c["amount"] for c in l1["charges"] if c["type"] == "fpa")
        summ.append(sl_("Net Electricity Charges", "net_charges", round(energy + subsidy, 2)))
        summ.append(sl_("Current Bill", "current_bill", l1["current_bill"], money_style))
        if l1["arrears"] is not None:
            summ.append(sl_("Arrears", "arrears", l1["arrears"]))
        if fpa_amt:
            summ.append(sl_("Total FPA", "total_fpa", fpa_amt))
        summ.append(sl_("Grand Total", "grand_total", l1["payable_within_due_date"], money_style))

    # ---- history -------------------------------------------------------------
    hist = []
    for i, h in enumerate(fx.get("history", [])):
        lab = re.sub(r"\s*\(.*\)$", "", h["label_printed"])
        c = "high"
        for k, v in fx.get("_confidence", {}).items():
            if k.startswith("history[%s]" % h["label_printed"]):
                c = v
        hist.append({"month_label_as_printed": lab, "period": h["period"],
                     "is_current_month": ke and i == len(fx["history"]) - 1,
                     "units_text": num_text(h["units"]), "units": h["units"],
                     "bill_text": fmt_amount(h.get("bill_amount"), money_style), "bill_amount": h.get("bill_amount"),
                     "payment_text": fmt_amount(h.get("payment_amount")), "payment_amount": h.get("payment_amount"),
                     "adjustment_text": None, "adjustment_amount": None,
                     "status": h.get("status"), "confidence": c})
    payments = []
    for p in fx.get("payments", []):
        payments.append({"month_label_as_printed": p["label_printed"], "period": p["period"],
                         "billed_text": fmt_amount(p["billed_amount"]), "billed_amount": p["billed_amount"],
                         "pay_date_text": date_text(p["pay_date"], "ke_dash2"),
                         "payment_text": fmt_amount(p["payment_amount"]), "payment_amount": p["payment_amount"],
                         "confidence": "high"})

    # ---- late payment --------------------------------------------------------
    tiers = []
    ntbp = l1["payable_after_due_date"] is None and not ke
    for t in fx.get("late_payment_tiers", []):
        m = re.search(r"\((\d+%)\)", t["label"])
        w = re.search(r"((Till|Upto|After|after|from)\s.*)$", t["label"])
        window = w.group(1) if w else None
        if window:
            window = re.sub(r"\s*\(NOT TO BE PAID\)", "", window)
        tiers.append({"label": t["label"].split(" / ")[0] if ke else t["label"].split(" / ")[-1].replace(" (NOT TO BE PAID)", ""),
                      "rate_text": m.group(1) if m else None,
                      "surcharge_text": fmt_amount(t["surcharge_amount"]), "surcharge_amount": t["surcharge_amount"],
                      "payable_text": "NOT TO BE PAID" if t["payable_amount"] is None and ntbp
                                      else fmt_amount(t["payable_amount"], "plain", "Rs." if ke else ""),
                      "payable_amount": t["payable_amount"],
                      "window_text": window, "confidence": "high"})
    late = {"tiers": tiers, "not_to_be_paid": ntbp,
            "evidence": "Bill Calculation LPS rows / Amount Due tile" if ke else "Right panel: L.P SURCHARGE / PAYABLE AFTER DUE DATE"}

    # ---- fpa reference / subsidy note ----------------------------------------
    if fpa.get("month") is None and fpa.get("amount") is None:
        fpa_ref = {"month": None, "month_text": None, "units": None, "rate": None, "amount_text": None,
                   "amount": None, "source": "none", "source_text_translated": None,
                   "evidence": fpa.get("source_text"), "confidence": "high"}
    elif ke:
        fpa_ref = {"month": fpa["month"], "month_text": month_text(fpa["month"], "ke"), "units": fpa["units"],
                   "rate": fpa["rate"], "amount_text": fmt_amount(fpa["amount"]), "amount": fpa["amount"],
                   "source": "charge_line_label", "source_text_translated": None,
                   "evidence": "Bill Calculation > FCA :" + month_text(fpa["month"], "ke"), "confidence": "high"}
    else:
        fpa_ref = {"month": fpa["month"], "month_text": month_text(fpa["month"], "long"), "units": fpa["units"],
                   "rate": fpa["rate"], "amount_text": fmt_amount(fpa["amount"]), "amount": fpa["amount"],
                   "source": "urdu_box",
                   "source_text_translated": "This bill also includes Rs %s fuel price (FPA) for %s units consumed in %s."
                                             % (fmt_amount(fpa["amount"]), fpa["units"], month_text(fpa["month"], "long")),
                   "evidence": "Yellow Urdu box", "confidence": "high"}
    subsidy = next((c["amount"] for c in l1["charges"] if c["type"] == "subsidy"), None)
    if subsidy is not None and not ke:
        sub_note = {"present": True, "amount_text": fmt_amount(abs(subsidy)), "amount": abs(subsidy),
                    "text_translated": "The Government of Pakistan has provided a subsidy of Rs %s on this bill."
                                       % fmt_amount(abs(subsidy)),
                    "evidence": "Yellow Urdu box, second line"}
    else:
        sub_note = {"present": False, "amount_text": None, "amount": None, "text_translated": None, "evidence": None}

    notes = " ".join(fx.get("_notes", [])[:1])
    return {
        "layout_family": fam,
        "layout_reason": {"A": "Orange K-Electric layout with Bill Calculation block.",
                          "B": "Navy boxed IESCO new format, clean scan.",
                          "C": "Navy IESCO new format photographed.",
                          "D": "LESCO classic pink/blue grid.",
                          "E": "LESCO new format phone photo (net metering or commercial)."}[fam],
        "image_quality": {"readable": True,
                          "issues": ["perspective", "overprint_misaligned"] if fam == "E" else [],
                          "notes": "Synthetic tool input built from the hand-checked fixture."},
        "language_notes": None if ke else "Yellow Urdu notes translated.",
        "fields": {k: F[k] for k in SCALARS},
        "meter_registers": regs,
        "charge_lines": charge_lines,
        "tax_lines": tax_lines,
        "summary_lines": summ,
        "history": hist,
        "history_source": "bar_chart" if ke else ("table" if hist else "none"),
        "payments": payments,
        "late_payment": late,
        "fpa_reference": fpa_ref,
        "subsidy_note": sub_note,
        "net_metering_indicators": list(fx.get("net_metering_evidence", [])),
        "customer_type": ("NM" if net_meter else "STAR") if ke else None,
        "category": None,
        "tariff_category": None if ke else ("COMMERCIAL" if (l1["tariff"] or "").startswith("A-2") else "DOMESTIC"),
        "connection_status": None,
        "percent_split": {"energy_pct": None, "tax_pct": None, "evidence": None},
        "redacted_fields": ["name_and_address", "account_number"],
        "handwriting_present": False,
        "stamps_present": code in ("IESCO_0004", "KESC_0008"),
        "reread_fields": [],
        "reading_notes": notes or None,
    }


# ----------------------------------------------------------------------------- validator
def validate(node, schema, path, errors):
    t = schema.get("type")
    types = t if isinstance(t, list) else [t] if t else []
    pymap = {"object": dict, "array": list, "string": str, "boolean": bool, "null": type(None)}

    def ok_type(tp):
        if tp == "number":
            return isinstance(node, (int, float)) and not isinstance(node, bool)
        if tp == "integer":
            return isinstance(node, int) and not isinstance(node, bool)
        return isinstance(node, pymap[tp])
    if types and not any(ok_type(tp) for tp in types):
        errors.append("%s: type %s not in %s" % (path, type(node).__name__, types))
        return
    if "enum" in schema and node not in schema["enum"]:
        errors.append("%s: %r not in enum" % (path, node))
    if isinstance(node, dict):
        props = schema.get("properties", {})
        for k in schema.get("required", []):
            if k not in node:
                errors.append("%s: missing required key %s" % (path, k))
        if schema.get("additionalProperties") is False:
            for k in node:
                if k not in props:
                    errors.append("%s: unexpected key %s" % (path, k))
        for k, v in node.items():
            if k in props:
                validate(v, props[k], path + "." + k, errors)
    if isinstance(node, list) and "items" in schema:
        for i, v in enumerate(node):
            validate(v, schema["items"], "%s[%d]" % (path, i), errors)


# ----------------------------------------------------------------------------- SQL loader
def q_chunks(text, size=1000):
    """Split for to_clob(q'~...~') literals; a chunk may not contain the closing ~'."""
    chunks, i = [], 0
    while i < len(text):
        c = text[i:i + size]
        while c.endswith("~") or "~'" in c:
            c = c[:-1]
        chunks.append(c)
        i += len(c)
    return chunks


def sql_clob(var, text):
    lines = ["    %s := null;" % var]
    for c in q_chunks(text):
        lines.append("    %s := %s || to_clob(q'~%s~');" % (var, var, c))
    return "\n".join(lines)


def main():
    schema = json.load(open(SCHEMA, encoding="utf-8"))["input_schema"]
    os.makedirs(OUT_DIR, exist_ok=True)
    codes = sorted(f[:-5] for f in os.listdir(FIXTURES) if f.endswith(".json"))
    blocks, bad = [], 0
    for code in codes:
        fx = json.load(open(os.path.join(FIXTURES, code + ".json"), encoding="utf-8"))
        ti = build(fx)
        errors = []
        validate(ti, schema, "$", errors)
        status = "OK" if not errors else "%d schema errors" % len(errors)
        print("%-11s family %s  charges %d  taxes %d  history %d  -> %s"
              % (code, ti["layout_family"], len(ti["charge_lines"]), len(ti["tax_lines"]), len(ti["history"]), status))
        for e in errors[:20]:
            print("    " + e)
        bad += bool(errors)
        with open(os.path.join(OUT_DIR, code + ".json"), "w", encoding="utf-8", newline="\n") as f:
            json.dump(ti, f, ensure_ascii=False, indent=1)
            f.write("\n")
        ti_txt = json.dumps(ti, ensure_ascii=True, separators=(",", ":"))
        ex_txt = json.dumps(fx["level1"], ensure_ascii=True, separators=(",", ":"))
        blocks.append("prompt == %s\ndeclare\n    l_ti clob;\n    l_ex clob;\nbegin\n%s\n%s\n"
                      "    bd_test_extract.run_case('%s', '%s', l_ti, l_ex);\nend;\n/\n"
                      % (code, sql_clob("l_ti", ti_txt), sql_clob("l_ex", ex_txt), code, fx["layout_family"]))
    sql = ("-- GENERATED by source/tests/build_tool_inputs.py -- do not edit by hand.\n"
           "-- Loads the synthetic record_bill tool inputs of the 5 TRAINING bills and the\n"
           "-- expected Level 1 objects, then runs BD_TEST_EXTRACT (no LLM).\n"
           "-- Usage: ./source/scripts/sql.ps1 -File source/tests/tool_inputs/run_extract_test.sql\n"
           "set define off\nset serveroutput on size unlimited\nset feedback off\n"
           "whenever sqlerror exit failure rollback\n"
           "exec bd_test_extract.reset\n\n" + "\n".join(blocks) +
           "\nexec bd_test_extract.test_merge_verify\nexec bd_test_extract.summary\ncommit;\n")
    with open(os.path.join(OUT_DIR, "run_extract_test.sql"), "w", encoding="ascii", newline="\n") as f:
        f.write(sql)
    print("wrote %d tool inputs + run_extract_test.sql to %s" % (len(codes), OUT_DIR))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
