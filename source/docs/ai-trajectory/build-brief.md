# CLAUDE CODE BUILD BRIEF — "Utility Bill Decoder" (10P App Challenge 001)
### Oracle APEX (APEXlang) · ORDS · Oracle AI Database · schema `BILLCLG`

> Saved verbatim from the user's first build prompt (2026-12-04) as part of the AI-trajectory deliverable. Folder paths in §0.3 and §8 describe the target layout.

---

## 0. Your setup, your role, and how to work

### 0.1 What already exists (the user did this)
- An APEX **workspace** for this challenge, with parsing schema **`BILLCLG`**.
- An **empty APEX application**, exported as **APEXlang**. That export is in this folder: Claude Code was started from it.
- The user will give you the **DB connection details for `BILLCLG`**. You may run SQL/PLSQL and **import the app** yourself.
- Versions to target: the latest APEX (26.x, which has APEXlang), the latest ORDS, and Oracle AI Database 26ai. **Check them; do not assume.**

### 0.2 Your role
You are a senior Oracle APEX / PL/SQL / ORDS architect and an applied-AI engineer, building a competition entry with a hard deadline. **Accuracy is scored first. Polish comes second.** The organisers say that polish does not make up for wrong numbers. The bar is "world-class", meaning correct, robust and beautiful, in that order.

### 0.3 First 30 minutes: discovery, then a short report (no feature code yet)
1. **Map the folder.** List it, identify the APEXlang export (application ID, alias, files, how pages and shared components are laid out) and the Universal Theme style. Read a few page files to learn the syntax **from the export itself**. Do not invent APEXlang syntax from memory.
2. **Connection.** Ask the user for host/port/service and the password, or for an existing SQLcl saved connection. Store them **only** in `.env` (git-ignored) and/or a SQLcl saved connection: `conn -save billclg -savepwd BILLCLG@//host:port/service`, then `sql -name billclg`. Never echo the password into files, logs or commits.
3. **Environment checks.** Run these and report the results:
   - `sql -V` (SQLcl version), then `help apex` inside SQLcl to find the **APEXlang import/export commands this SQLcl version has**. Use the documented commands only.
   - `select version_no, api_compatibility from apex_release;` and `select banner_full from v$version;`
   - workspace ID, and app ID from `apex_applications where owner = 'BILLCLG'`
   - ORDS version (from `ords_metadata.ords_version` if visible, or ask the user)
   - privileges: `select * from session_privs;`, and whether `BILLCLG` can create jobs, ORDS modules and credentials
   - **Outbound HTTPS to `api.anthropic.com`.** Try `apex_web_service.make_rest_request` (wallet `system:` on 23ai+). If it fails with an ACL or certificate error, **do not try to work around it**. Write `db/00_admin_prereqs.sql` (ACL for `BILLCLG` and the APEX engine user, plus `GRANT CREATE JOB`) for the user to run as DBA, and tell them exactly that.
   - whether this APEX version has an **Anthropic Generative AI Service** type and `APEX_AI.GENERATE` with attachments and tools (26.1+)
4. **Round-trip test before building.** Make one trivial change to the app (e.g. the app's version string) in the APEXlang files, import it, export it again, and diff. This proves the edit → import → verify loop works before you depend on it.
5. **Data files.** Make sure the bills and templates are in the folder (ask the user to copy them in if not):
   ```
   data/train/bills/  IESCO_0004.jpg KESC_0004.png KESC_0008.png LESCO_0005.png LESCO_0006.png
   data/test/bills/   IESCO_0002 IESCO_0003 IESCO_0005 KESC_0002 KESC_0003 KESC_0005 KESC_0006 LESCO_0001 LESCO_0002 LESCO_0008
   data/test/csv/     level1.csv level2.csv
   ```
6. Report your findings and a proposed folder layout (§8). Then start building **without waiting**, unless a blocker needs the user (password, DBA script, missing files).

### 0.4 Standing rules (copy these into `CLAUDE.md`)
1. **The APEXlang files in this repo are the source of truth for the app.** The loop is: edit the files → import with SQLcl → check in the DB (`apex_application_pages`, etc.) → open the page and confirm. If the user changes anything in App Builder, **export again first** and only then edit the files, so you never overwrite their work. Import after each logical change, not after every line. Commit after each green step.
2. **All database objects are versioned scripts** in `source/db/` and can be re-run (`create or replace`, guarded DDL). Never leave an object that exists only in the DB. Prefix every object `BD_`.
3. **Deliver complete files, never fragments.** Whole package specs and bodies, whole JS and CSS files.
4. **CSS rule:** any page/HTML/template-component work comes with its CSS. Use **one** stylesheet, `bd-app.css`, with the `bd-` prefix. Add only net-new rules. No parallel class systems, no inline styles. JS goes in `bd-app.js` / `bd-upload.js` under a `bd` namespace. Upload them as **application static files** (through the APEXlang export, or `apex_application_install`/the static-file API, whichever this version supports) and reference them as `#APP_FILES#`.
5. **Calculate every number in code.** Verify each milestone by running the training bills end to end and showing the results. For UI work, check the browser console and network calls, and say what you checked.
6. **Never hard-code results.** No value read from a **test** bill may appear in code, prompts, fixtures or seed data. Both CSVs must be produced by the code (the organisers may re-run it). Hand-checked fixtures are allowed **for training bills only**.
7. **Secrets:** the API key goes into an APEX **Web Credential** (created by `scripts/install` from `.env`) and is never committed. `.gitignore` covers `.env`, `*.log` and any wallet files.
8. **AI trajectory is a deliverable.** Keep `source/docs/ai-trajectory/` up to date: this brief, a short log of the key prompts you received and the decisions you made, every LLM API prompt file, and an export of `BD_LLM_LOG`. At the end, remind the user to export the Claude Code session transcripts (`~/.claude/projects/<this-folder>/`) into that folder.
9. Use git if it is not already initialised. Make small commits with clear messages.

---

## 1. The challenge (summarised from the official participant guide)

**10P App Challenge 001: Utility Bill Decoder.** Build an AI-powered app that reads a Pakistani electricity bill (K-Electric, LESCO or IESCO), extracts its details and explains them in plain language.

- **Input:** bill images (.png/.jpg). They may be scans, screenshots or phone photos. Some are tilted, some are partly in Urdu, and some carry handwriting or bank stamps. Personal data is covered with grey or black boxes.
- **Deadline:** **Sunday 06-Dec-2026, 23:59 PKT**. Late submissions are refused. Resubmitting is allowed, and only the latest submission counts. Plan to submit a complete version by **Sunday 20:00** and use the rest as buffer.
- **Do not overwrite or edit** the files in `data/test/`.
- **Data:** 5 training bills, which have no answers: `IESCO_0004.jpg`, `KESC_0004.png`, `KESC_0008.png`, `LESCO_0005.png`, `LESCO_0006.png`. There are 10 test bills: `IESCO_0002, IESCO_0003, IESCO_0005, KESC_0002, KESC_0003, KESC_0005, KESC_0006, LESCO_0001, LESCO_0002, LESCO_0008`. `bill_id` is the file name without its extension. Files named KESC give the provider value **`KE`**.
- **Three required parts:**
  1. **Level 1:** one JSON object per bill, written into `level1.csv` (10 rows, columns `bill_id,json`).
  2. **Level 2:** 12 fixed questions per bill, answered and written into `level2.csv` (120 rows, columns `bill_id,question_id,question,answer`).
  3. **The app:** upload a bill and see the image, see the extracted details, ask free-form questions, generate both CSVs from a folder of bills, and get clear errors (unreadable image, missing API key, model error).
- **Rules:** any LLM is allowed, and local OCR is allowed. **Prohibited:** ready-made invoice or receipt extraction services (Azure prebuilt-invoice, Textract AnalyzeExpense, Mindee). Every model and service used must be listed in README.md, and the list must match the code. Both CSVs must be **generated by code**.
- **Scoring:** extraction accuracy (missing fields and invented values count against you), answer quality (correct numbers, grounded in the bill, saying clearly when data is missing), the working app, engineering quality, AI design ("model used where it adds the most value") and reproducibility from the README.

### 1.1 Level 1 JSON contract (exact key order, all keys always present)

```json
{
  "provider": "KE | LESCO | IESCO",
  "tariff": "string",
  "sanctioned_load_kw": number,
  "bill_month": "YYYY-MM",
  "reading_date": "YYYY-MM-DD",
  "issue_date": "YYYY-MM-DD",
  "due_date": "YYYY-MM-DD",
  "previous_reading": number,
  "current_reading": number,
  "units_consumed": number,
  "charges": [ { "type": "energy|fixed|fpa|quarterly_adjustment|surcharge|meter_rent|subsidy|other", "amount": number } ],
  "total_charges": number,
  "taxes": [ { "type": "gst|electricity_duty|income_tax|municipal_tax|other_tax", "amount": number } ],
  "total_taxes": number,
  "current_bill": number,
  "arrears": number,
  "payable_within_due_date": number,
  "payable_after_due_date": number
}
```

**Rules (follow them exactly):**
- Extract values **as printed**. Do not recalculate, round or correct them.
- Amounts are plain numbers in PKR: remove "Rs." and commas, so `Rs. 19,964` → `19964`. **Numbers must not be quoted strings.**
- Credits and subsidies are **negative**: `38209CR` → `-38209`. A subsidy printed as a positive number is still returned as negative.
- Dates: `22nd Sep 2026` → `2026-09-22`, `MAR 2026` → `2026-03`, `24 AUG 26` → `2026-08-24`.
- Return `null` for anything that is not printed, is blank, is covered by a grey box or cannot be read. **A correct null scores as correct. Do not guess.** Return `[]` for an empty list.
- Do not output personal identifiers: no names, addresses, CNIC, or account, reference, consumer or meter numbers.
- `tariff`: exactly as printed (`A1-R`, `A-1a(01)`, `A-1A(01)`, `A-2a(04)`).
- `charges`: one entry per line in the **charges section**. Skip blank lines and lines printed as 0. If the same type appears more than once, keep separate entries (KE prints two "Uniform Quarterly Adjustment" lines, one negative). **The section a line is printed in decides charge or tax, not the line's name.**
- `taxes`: one entry per line in the tax or government section. **If only one combined tax amount is printed, return `[]` and put that amount in `total_taxes`.**
- `total_charges` / `total_taxes`: the printed subtotal, or null if none is printed.
- `arrears`: previous dues carried forward. Keep the printed sign. Null if blank.
- `payable_after_due_date`: if several late amounts are printed, use the **highest**.
- Charge types: energy (Variable Upto… Units, Cost of Electricity, Variable Peak/Off Peak), fixed, fpa (FPA and FCA), quarterly_adjustment (QTA, Uniform Quarterly Adjustment), surcharge (Additional Surcharge (PHL), F.C Surcharge), meter_rent (meter or service rent), subsidy (negative), other.
- Tax types: gst (Sales Tax, GST, GST on FPA), electricity_duty (ED, ED on FPA), income_tax, municipal_tax (KE "MUCT (KMC)"), other_tax (extra tax, further tax, TV fee).

**CSV format:** write each JSON object on one line in the `json` cell, with the cell quoted and every quote inside it doubled. Keep the template's column names and row order. Never change `bill_id`, `question_id` or `question`. Write UTF-8. Leave no cell empty.

### 1.2 Golden example (training bill KESC_0008; use it as a regression fixture)

Read from the training image. The challenge guide confirms provider, tariff and sanctioned load:

```json
{"provider":"KE","tariff":"A1-R","sanctioned_load_kw":3,"bill_month":"2026-04","reading_date":"2026-04-03","issue_date":"2026-04-07","due_date":"2026-04-21","previous_reading":8819,"current_reading":8970,"units_consumed":151,"charges":[{"type":"fixed","amount":900.00},{"type":"energy","amount":1054.00},{"type":"energy","amount":663.51},{"type":"quarterly_adjustment","amount":52.91},{"type":"fpa","amount":125.27},{"type":"surcharge","amount":64.93}],"total_charges":2860.62,"taxes":[{"type":"electricity_duty","amount":29.41},{"type":"gst","amount":520.21},{"type":"municipal_tax","amount":20.00}],"total_taxes":569.62,"current_bill":3430.24,"arrears":-0.53,"payable_within_due_date":3430,"payable_after_due_date":3716}
```

Golden Level 2 style answers from the guide (same bill):
- *"How much of my bill is taxes?"* → "Taxes and duties total PKR 569.62 out of your current bill of PKR 3,430.24, or about 16.6%. The bill shows a split of 83.39% energy charges and 16.61% taxes. The tax lines are sales tax (PKR 520.21), electricity duty (PKR 29.41) and MUCT (KMC) (PKR 20.00)."
- *"How many months in my history went above 200 units?"* → "Two of the 12 previous months exceeded 200 units: July 2025 (239) and August 2025 (203). The current month used 151 units, so the count is two whether or not the current month is included."

Build your own hand-checked Level 1 fixtures for the other four training bills as well, so `bd_test` can show a field-level accuracy score.

### 1.3 The 12 Level 2 questions (same for every bill)

| ID | Question |
|---|---|
| Q1 | Is this a net-metered (solar) connection or a standard connection? How did you tell? |
| Q2 | Which month in the last 12 months had the highest units consumed? |
| Q3 | How much fuel adjustment am I being charged (shown as FPA or FCA on the bill), and for which month? |
| Q4 | If I don't pay on time, what late payment surcharges will be added? |
| Q5 | Am I consuming more units than in the same month last year? |
| Q6 | What are my average monthly units consumed, and how does this month compare? |
| Q7 | How many more units do I consume in summer (June-August) than in winter (December-February)? |
| Q8 | Looking at the payments for the 12 months shown on the bill, have I been paying every bill? |
| Q9 | Have my units consumed gone up or down over the last 3 months? |
| Q10 | Based on the 12 months trend, how many units should I expect to consume next month? |
| Q11 | If I wanted to spread my electricity cost evenly across the year, how much should I set aside each month? |
| Q12 | If I consume the same units as last month, what would my bill be roughly? |

**Answer rules:** the numbers must be right (compute them in code), answers use only information on the bill (no outside tariff rates), estimates are labelled and their method explained, ambiguous questions state the reading used or answer both, no personal identifiers, and English only even when the source text is Urdu.

---

## 2. Bill layouts we must handle (studied from the 15 supplied images)

This is layout knowledge, not answers. Put it in the extraction system prompt as **provider layout cards**. The model first classifies the layout family, then applies that family's card.

### Family A: K-Electric (KE) modern bill (orange theme, "You are a STAR Customer")
- Header: `Bill Month: Sep-26`, `Issue Date: 08-Sep-2026`. Customer Information box: `Sanc Load`, `Conn Load`, `Tariff` (`A1-R`), `Customer Type` (`STAR`, or `NM` for net metering).
- **Reading date** is in the Bill Calculation header: `Reading Date: 04-Sep-26 | No.of Month(s): 1`. **Due date** is in the "Due Date" tile (`22nd Sep 2026`).
- "Electricity You Have Used": one `Energy` row (previous, current, units), **or several register rows** (`Energy - Off Peak`, `Energy - Peak`, and for net metering also `Import Energy Off Peak`, `Import Energy Peak`).
- **Bill Calculation** is the charges section. Line items have Units × Rate = Amount: Fixed Charges, Variable Upto N Units (Protected/Unprotected), Variable Off Peak / Variable Peak, **two** Uniform Quarterly Adjustment lines (one is often negative), `FCA :Jul-26` (the fuel adjustment **reference month** is in the label, and its units differ from the current units), Additional Surcharge (PHL). Subtotal row **"Electricity Charges"** gives `total_charges`.
- Taxes: Electricity Duty, Sales Tax u/s 3(1), MUCT (KMC) → municipal_tax. Subtotal **"Taxes and Duties"** gives `total_taxes`.
- **"Electricity Charges for current month"** gives `current_bill`. `Opening Balance`, `Payments/Adjustment`, **`Previous Dues`** (gives `arrears`, sign kept, e.g. -0.41), `Remaining Dues`, `Amount Payable within Due Date`, Late Payment Surcharge (5%) and (10%) with their amounts, `Amount Payable from …with 5% LPS`, and `Amount Payable after … with 10% LPS` (the highest, so this is `payable_after_due_date`).
- **13 Month Usage History** is a **bar chart with numbers printed on rotated bars**. It covers 13 months including the current month (e.g. Sep-25 … Sep-26). The year labels 2025/2026 sit above a dashed divider. Read the bar labels, not the bar heights.
- **Billing & Payment History** shows **only 3 months** (MM/YY, billed amount, pay date, payment). Q8 and Q11 must say that only 3 months of payments are printed.
- A "PAID" stamp may overlap the header. Ignore it.
- **Net-metering variant:** Customer Type `NM`, import registers, a **"Net Metering Benefit"** line (large negative), a negative "Previous Dues", Amount Due `Rs. 0`, an "Outstanding Balance" line, and a message-board note about prosumer regulations. There are no LPS lines, so `payable_after_due_date` is the printed 0 or null if not printed. Decide and document.

### Family B: IESCO / LESCO "new" format (navy blue boxes)
- CONSUMER DETAIL: Category (Protected/Unprotected), SAN LOAD, Tariff Category, TARIFF (`A-1A(01)`). The BILL MONTH box has READING DATE, ISSUE DATE and DUE DATE, written like `27 SEP 26`.
- METER INFO: MF, previous, present, units.
- **BILL CHARGES BREAKDOWN is coarse:** `Total Electricity Charges`, `Subsidies`, `Net Electricity Charges NN.NN %`, `Taxes NN.NN %`, `Current Bill`. Right column: `Arrears`, `Installment`, `Adjustments`, `W.E Credit`, `Lock Open Credit`, **`Total FPA`**. Then `Grand Total`. Note that **Grand Total = Current Bill + Total FPA (+ arrears)**, so FPA sits outside "Current Bill" in this format.
- **Taxes are one combined figure**, so by the rule `taxes: []` and `total_taxes` = that figure.
- Right panel: PAYABLE WITHIN DUE DATE, and L.P SURCHARGE with **two tiers** (e.g. 62 / 124) plus PAYABLE AFTER DUE DATE "Till dd-MMM-yy" and "After dd-MMM-yy". Take the highest. The date text may be corrupted (e.g. `Till 01--CT`); read the amounts anyway.
- **Yellow Urdu box:** "آپ کے اس بل میں جولائی 26 کے صرف شدہ یونٹس 70 کے ایندھن کی قیمت (FPA) کے 172 روپے بھی شامل ہیں", which means "This bill includes Rs 172 FPA for 70 units consumed in July 26". **This is the FPA reference month and units for Q3.** A second Urdu line states the subsidy amount ("…حکومتِ پاکستان کی جانب سے 1,393 روپے کی سبسڈی…"). Translate both.
- **BILL HISTORY: 12 months** in two columns (MONTH, STATUS (may be `EX`), UNITS, BILL, PAYMENT). A payment of 0 means unpaid, or not yet paid for the latest month. Usually the current bill month is **not** in this table (e.g. Sep25–Aug26 on a Sep26 bill). Some rows show odd values, e.g. a negative bill with a larger payment. Extract them as printed.
- A meter photo may appear on the right. Ignore it, because its digits are not billing data.

### Family C: IESCO phone photo (same layout as B, but photographed)
- Perspective tilt, folds, shadows, and **handwriting** (e.g. a payment date, bank name, circled totals). **Ignore all handwriting.** Only printed values count.
- The FPA reference may sit in a yellow box with a different shape: "Jun-26 … 412 … @0.7503 … 371". Read the month, units, rate and amount.
- The first history row may overlap the header row and be garbled. Return null or skip a history value you cannot read cleanly, and say so.

### Family D: LESCO "old/classic" web bill (pink/blue grid)
- Top strip: CUSTOMER ID, TARIFF, CONNECTION DATE, S. LOAD, ED@ (e.g. 1.5%), BILL MONTH (`APR 26`), Reading Date, ISSUE DATE, DUE DATE.
- **LESCO CHARGES** gives the charges section: UNITS CONSUMED (a count, **not money; skip it**), COST OF ELECTRICITY (energy), METER RENT, SERVICE RENT, FUEL PRICE ADJUSTMENT (fpa), F.C SURCHARGE (surcharge), QUARTERLY TARIFF ADJUSTMENT, FIXED CHARGES, and TOTAL (gives `total_charges`).
- **GOVT. CHARGES** gives the tax section: ELECTRICITY DUTY, GST, INCOME TAX, EXTRA TAX, FURTHER TAX, RS TAX, GST ON FPA (→ gst), EXTRA TAX ON FPA, FURTHER TAX ON FPA, INCOME TAX ON FPA, ED ON FPA (→ electricity_duty), RS TAX ON FPA, and TOTAL (gives `total_taxes`). Skip blank lines. PROG IT PAID FY and similar lines are informational. Decide and document how to treat them.
- TOTAL CHARGES column: ARREAR/AGE, CURRENT BILL, INSTALLMENT, SUBSIDIES, TOTAL FPA, PAYABLE WITHIN DUE DATE, L.P.SURCHARGE (two tiers), PAYABLE AFTER DUE DATE (Upto/After).
- `FPA FEB-26 @ 1.4235` printed under the meter block gives the FPA reference month and rate.
- History: 12 months (APR-25 … MAR-26) with UNITS, BILL, ADJ., PAYMENT.

### Family E: LESCO net-metering / commercial photos (light blue, phone photos)
- "NET METERING CONNECTION" text, **several register rows** in METER INFO (e.g. three rows: import, export and an MDI-like register), amounts with a `CR` suffix (`54770CR` → -54770), "NOT TO BE PAID", **negative units and bills in history**, tariff like `A-1b(03)T`, and MDI.
- Commercial variant: `TARIFF CATEGORY COMMERCIAL`, `A-2a(04)`. Arrears may be printed oddly (e.g. `39411 / 2`). Read conservatively and document the rule you chose.
- History rows may have a BILL but no PAYMENT for several months. Q8 must count these correctly.

### Ambiguities you must decide on: one consistent rule each, written in the README "Design decisions"
1. **Multi-register meters** (KE peak/off-peak, net-metering import/export, LESCO multi-row): what goes into `previous_reading`/`current_reading`? Recommended: if there is exactly one register, use it. If there are several, return **null** for both readings, because no single printed value exists and the rules say "don't guess", and keep `units_consumed` as the **printed billed units** (KE shows `901 units` in the Current Month tile). Store every register in the detail tables and show them in the UI.
2. **IESCO/LESCO new-format charges:** recommended `charges = [energy: Total Electricity Charges, subsidy: -Subsidies (if non-zero), fpa: Total FPA (if non-zero)]`, `total_charges = null` (or Net Electricity Charges: pick one and justify it), `taxes = []`, `total_taxes = Taxes`, `current_bill = Current Bill`.
3. **KE "Net Metering Benefit"**: it is printed below "Current Bill Amount", outside the charges subtotal. Recommended: exclude it from `charges`, and expose it in the detail tables and in Q1.
4. **"Last 12 months"** when history has 13 months (KE) or 12 months that exclude the current month (IESCO/LESCO): define the window explicitly in each answer. When the result differs between "12 history months" and "history + current month", give both.

---

## 3. Target architecture

```
Browser ── APEX 26.x app (built and edited as APEXlang in this repo, Universal Theme)
  │  upload ─► client-side JS: EXIF orientation fix, resize, two zoomed tiles (canvas)
  ▼
ORDS ──► APEX pages ──► PL/SQL packages in schema BILLCLG (all logic in the DB)
                          ├─ BD_LLM        : provider-neutral LLM gateway (Anthropic Messages API via APEX_WEB_SERVICE)
                          ├─ BD_EXTRACT    : vision extraction → raw JSON → normalise → validate → (re-read) → persist
                          ├─ BD_VALIDATE   : arithmetic and consistency checks, field-level flags
                          ├─ BD_L1         : builds the exact Level 1 JSON (key order, number types, nulls)
                          ├─ BD_ANALYTICS  : deterministic history maths (avg, max, YoY, seasonal, trend, forecast)
                          ├─ BD_QA         : 12 canonical answer builders + free-form Q&A (router + grounded LLM)
                          ├─ BD_BATCH      : folder run via DBMS_SCHEDULER, progress, CSV generation
                          └─ BD_CSV        : RFC-4180 CSV writer (UTF-8, quote doubling, template order)
ORDS REST module /bd/v1/ ──► CLI: scripts/generate.sh uploads a folder of bills and downloads both CSVs
```

**Batch jobs need an APEX session.** `APEX_WEB_SERVICE` with Web Credentials and `APEX_AI` need an APEX session context. Inside DBMS_SCHEDULER jobs and ORDS handlers, call `apex_session.create_session(p_app_id, p_page_id, p_username)` first (or `apex_util.set_workspace` + `apex_session` as the version requires), and delete the session afterwards. Test this early.

**Main design principle: use the LLM for perception and language, and PL/SQL for arithmetic.**
- The vision model only **reads** the bill into a rich structured JSON.
- **All calculations** for Level 2 are done in PL/SQL (`BD_ANALYTICS`). The 12 canonical answers are built from deterministic templates with the computed numbers. An optional LLM "polish" pass may reword them, but its output is accepted **only if the set of numbers is unchanged** (extract every number with a regex and compare). Otherwise keep the template answer.
- Free-form questions in the app: (1) a cheap model call routes the question to a canonical intent or "other"; (2) a canonical intent reuses the deterministic builder; (3) "other" goes to the LLM with the bill's facts JSON **plus** precomputed analytics, and, if `APEX_AI` supports tools in this version, PL/SQL tools (`get_history`, `compute_stats`, `calc`), so the model never does mental arithmetic. The system prompt forces grounding: "say 'the bill doesn't show X'" and "label estimates".

### 3.1 LLM gateway decision
- **Extraction:** call the **Anthropic Messages API directly** through `APEX_WEB_SERVICE.MAKE_REST_REQUEST` and an APEX **Web Credential** `BD_ANTHROPIC` (HTTP header `x-api-key`; created by the install script with `apex_credential` from `.env`, or added in Workspace Utilities if the API needs it), plus `anthropic-version: 2023-06-01`. Reason: full control over **forced tool use** (`tool_choice: {"type":"tool","name":"record_bill"}` with a strict `input_schema`), so the JSON is always valid. Also temperature 0, `max_tokens`, image blocks, token and latency logging, and retry handling. Wrap it so it can be replaced (`BD_LLM.call_vision`, `BD_LLM.call_text`).
- **Chat in the app:** if this APEX version has an **Anthropic Generative AI Service** (26.1+), configure one and use `APEX_AI.GENERATE`/`CHAT` (with tools) for the chat region. That shows off native APEX AI. Otherwise use the same `BD_LLM` gateway.
- **Models (config-driven, never hard-coded):** extraction `claude-sonnet-5-5`; optional verification re-read `claude-opus-5-5`; routing, polish and chat `claude-haiku-5-5`. Keep them in `BD_CONFIG`, and mirror them in `.env.example`.
- **Networking:** on a self-managed DB, the DBA adds an ACL for `api.anthropic.com:443` for `BILLCLG` and the APEX engine user (`DBMS_NETWORK_ACL_ADMIN.APPEND_HOST_ACE`). Write this in `db/00_admin_prereqs.sql` for the user to run. For TLS, use `utl_http.set_wallet('system:')` / `p_wallet_path => 'system:'` (23ai+ OS certificate store), or a wallet holding the root CAs. Set `p_transfer_timeout` to 180 s. On Autonomous DB, egress and certificates already work.
- **Images:** the Anthropic image limit is about 5 MB per image (base64). In the browser, fix EXIF orientation, convert to JPEG quality 0.9, and keep the long edge at **2000–2400 px**. For small-print accuracy, also send **2 zoomed tiles** (top half and bottom half, 15% overlap) with the full image in the same request, and tell the model the tiles are crops of the same page. Base64 with `apex_web_service.blob2clobbase64` and strip line breaks (`p_newlines => 'N'` or a `replace`).
- **Errors:** map 401 → "API key missing or invalid", 400 → "image rejected or request invalid", 413 → "image too large", 429/529 → retry with exponential backoff (3 tries), and timeout → retry once then fail clearly. A missing Web Credential or empty key is a **pre-flight check** shown in the UI before any upload.

### 3.2 Extraction pipeline (`BD_EXTRACT.process_bill(p_bill_id)`)
1. **Pre-flight:** the MIME type is image/png or image/jpeg; size is within limits; the API key is configured.
2. **Pass 1 (vision, forced tool `record_bill`):** the schema is a **superset** of Level 1:
   - `layout_family` (A–E), `image_quality` {readable: bool, issues[]}, `language_notes`
   - every Level 1 field, **each paired with an `evidence` string** (the printed label and raw text, e.g. `"Due Date tile: 22nd Sep 2026"`) and a `confidence` (high/medium/low). Evidence makes the model read rather than guess, and makes the UI auditable.
   - `meter_registers[]` {name, previous, current, units, mdi}
   - `charge_lines[]` {printed_label, section, type, amount_text, amount}
   - `tax_lines[]` {printed_label, section, type, amount_text, amount}
   - `history[]` {month_label_as_printed, period YYYY-MM, units, bill_amount, payment_amount, status, pay_date}, plus `history_source` (table/bar-chart/payment-panel). For KE, read the 13-month bar chart and the 3-month payment table separately.
   - `late_payment` {tiers[] {label, surcharge_amount, payable_amount, until_or_after_date_text}}
   - `fpa_reference` {month YYYY-MM, units, rate, amount, source_text_translated}
   - `subsidy_note` {amount, text_translated}, `net_metering_indicators[]` (exact printed evidence), `customer_type`, `category`, `connection_status`, `percent_split` {energy_pct, tax_pct}
   - `redacted_fields[]` (fields hidden by grey boxes), `handwriting_present` (bool, and the handwriting is ignored)
   - **Never** returns personal identifiers. The schema has no field for them, and the prompt forbids them.
3. **Normalise in PL/SQL**, not in the LLM: parse numbers (commas, `CR`, trailing minus, `Rs.`), dates (`22nd Sep 2026`, `24 AUG 26`, `08-Sep-2026`, `Sep-26`, `APR 26`, `JUL 2026`) and month labels (`Sep25`, `SEP25`, `AUG 25`, `APR-25`). Make subsidies negative. Drop zero and blank lines. Use one parsing package with unit tests.
4. **Validate (`BD_VALIDATE`)**. Checks produce flags. They never overwrite printed values:
   - `current_reading - previous_reading ≈ units_consumed` (× MF) for single-register meters
   - `sum(charges) ≈ total_charges` (KE) / `sum(taxes) ≈ total_taxes`
   - `total_charges + total_taxes ≈ current_bill` (KE); `current_bill + total_fpa (+arrears) ≈ payable_within` (IESCO/LESCO new)
   - `payable_after ≥ payable_within`; `issue_date ≥ reading_date`; `due_date > issue_date`; `bill_month` matches the dates
   - each history month is unique and the sequence has no gaps; for KE the last bar equals the current units
   - tolerance ±1 PKR for rounding
5. **Targeted re-read:** if any check fails or a key field has low confidence, run **Pass 2** with the same images, the Pass-1 values and the specific failed checks: "re-read only these fields; return what is printed even if it doesn't add up". Use the verification model from config. If both passes agree, accept. If they disagree, prefer the value whose arithmetic check passes. If neither passes, keep the Pass-2 printed value and flag it for the UI. **Do not let it "fix" maths that is wrong on the bill.**
6. **Persist** the raw JSON for both passes, the normalised rows, the flags, tokens and latency.
7. `BD_L1.to_json(p_bill_id)` builds the final JSON with `JSON_OBJECT(... NULL ON NULL RETURNING CLOB)` in the **exact key order**, with numbers as JSON numbers, and empty arrays as `[]`, not null.

### 3.3 Level 2 deterministic answer builders (`BD_QA.answer_canonical(p_bill_id, p_qid)`)
Each builder returns `answer_text`, `method_note`, `is_estimate` and `facts_json` (shown in the UI under "How we calculated this"). Write natural, specific English with PKR formatted like `PKR 3,430.24` and month names like `July 2025`. Name the months used. Say what is missing.

- **Q1 net metering:** look for `Customer Type NM`, "Net Metering Benefit", Import/Export registers, "NET METERING CONNECTION", `CR` amounts, negative units in history and "NOT TO BE PAID". Answer "net-metered" and quote the evidence, **or** "standard connection" and give the evidence: a single energy register, no export/import lines, no net-metering label, all history units positive.
- **Q2 highest month:** state the window (see the ambiguity rule). Report the max month and its units, and mention ties. If including or excluding the current month changes the answer, give both.
- **Q3 FPA/FCA:** amount(s) and reference month: the KE label `FCA :Jul-26`, units × rate = amount; the IESCO/LESCO Urdu box (translated) plus `Total FPA`; the LESCO classic `FPA FEB-26 @1.4235`, FUEL PRICE ADJUSTMENT, and TOTAL FPA including the GST/ED on FPA. Explain that the reference month is earlier than the bill month (FPA is charged with a lag).
- **Q4 late payment:** each tier's surcharge amount and the resulting payable amount with its date window. KE: 5% and 10% LPS amounts and the date ranges. IESCO/LESCO: two L.P surcharge figures plus the Till/After payable amounts. Net-metered or zero-due bills: say no surcharge applies or none is printed.
- **Q5 same month last year:** current units vs history[`bill_month - 12`]. Give the difference and %. If that month is not in the history, say so.
- **Q6 average:** mean of the history months (state the count and whether the current month is included; give both when they differ materially), then the current month's difference in units and %.
- **Q7 summer vs winter:** Jun–Aug vs Dec–Feb from the window. Give totals **and** per-month averages, list the months used, and handle missing months (compare averages and say why). Net-metering negative units: explain how they read.
- **Q8 payments:** for each history month with a bill amount, check whether payment is ≥ bill (paid), < bill (partial) or 0/blank (unpaid). Count them and list the exceptions. The latest month may show 0 because it is not yet paid, so say so. KE has only 3 payment rows, so answer for those 3 and say the bill does not print 12 months of payments. Opening balance ≈ payment is supporting evidence.
- **Q9 last 3 months trend:** the 3 most recent months (state whether the current month is included), with direction and change per step.
- **Q10 forecast (estimate):** the primary method is **seasonal-ratio**: units in the same calendar month last year × (sum of the last 3 months this year / sum of the same 3 months last year). Fall back to a 3-month average when the seasonal data is missing. Show the formula and inputs, round to whole units, and label it as an estimate.
- **Q11 monthly set-aside (estimate):** the average of the printed bill amounts over the 12 history months (IESCO/LESCO), with the months listed. KE has only 3 printed bill amounts, so say that and give an estimate: (current units' effective rate = current_bill / units_consumed) × average monthly units from the 13-month chart. Label it as an estimate, and warn that slab pricing makes this approximate. Net metering: explain credits.
- **Q12 same units as last month (estimate):** if "last month" means the previous history month, its **printed bill** is the most grounded figure. Also give an estimate at current rates: units × (current_bill / units_consumed), noting it ignores slabs, fixed-charge and FPA differences. State the interpretation. If the units are the same as this month, the bill is about the current bill.

Unit tests: a `BD_TEST` package that checks every builder against the training fixtures and the guide's golden answers.

### 3.4 Free-form Q&A in the app
- Router: a Haiku call returns `{intent: Q1..Q12|other, needs_clarification: bool}`.
- "other": grounded generation with the facts JSON, analytics and tools. The system prompt: answer only from the facts; use the calc tool for any arithmetic; label estimates; state the interpretation; English by default, Urdu if the user writes in Urdu or toggles Urdu (stretch); never output identifiers.
- Show source chips under each answer ("from: Bill Calculation · FCA :Jul-26") using the stored `evidence`.

---

## 4. Data model (prefix `BD_`; complete DDL with constraints, FKs, indexes, identity PKs and audit columns)

All objects live in schema **`BILLCLG`** and are created by scripts in `source/db/`.

- `BD_CONFIG` (key, value, is_secret). The API key lives in an APEX Web Credential, never in a table or in source control.
- `BD_RUN` (run_id, run_type SINGLE/BATCH, started, finished, status, counts, error)
- `BD_BILL` (bill_id, run_id, bill_code e.g. `KESC_0002`, provider_hint from the file name, file_name, mime_type, image BLOB, image_proc BLOB, tile1/tile2 BLOBs, width/height, status NEW→EXTRACTING→VALIDATED→ANSWERED→ERROR, layout_family, quality_json, l1_json CLOB `IS JSON`, flags_json, error_code, error_message, timestamps)
- `BD_EXTRACTION` (bill_id, pass_no, model, request_json without the base64 body, response_json, input_tokens, output_tokens, latency_ms, http_status)
- `BD_FIELD` (bill_id, field_name, value_text, value_num, value_date, evidence, confidence, flag)
- `BD_METER_REGISTER`, `BD_CHARGE_LINE` (seq, printed_label, section, type, amount), `BD_TAX_LINE`
- `BD_HISTORY` (bill_id, period DATE (first of month), label_printed, units, bill_amount, payment_amount, status, pay_date, source)
- `BD_LATE_TIER`, `BD_FPA_REF`
- `BD_QUESTION_TEMPLATE` (loaded from `level2.csv`: bill_code, question_id, question, row_order), `BD_L1_TEMPLATE` (bill_code, row_order)
- `BD_ANSWER` (bill_id, question_id, question, answer, method_note, is_estimate, facts_json, source CANONICAL/LLM/POLISHED, model)
- `BD_LLM_LOG` (every LLM call: purpose, model, prompt hash, full prompt text without images, response, tokens, latency, error). This is the **AI API prompts / trajectory** evidence for the submission, and the app exports it.
- Views: `BD_V_BILL_SUMMARY`, `BD_V_HISTORY_STATS`. Use a JSON-Relational Duality View for `BD_BILL` + lines if the DB supports it; it can back the ORDS REST payload neatly.

---

## 5. ORDS REST API (module `bd.v1`, base path `/bd/v1/`)

- `POST /bills` (raw image body, header `X-File-Name: KESC_0002.png`) → `{bill_id}`
- `POST /bills/{id}/process` → runs extraction and the canonical answers (sync or async)
- `GET /bills/{id}` → Level 1 JSON plus details
- `POST /bills/{id}/ask` `{question}` → answer JSON
- `POST /runs` (multipart: images + optional templates), `GET /runs/{id}` → progress
- `GET /runs/{id}/level1.csv`, `GET /runs/{id}/level2.csv` → `text/csv; charset=utf-8`
- Protect it with OAuth2 client credentials (ORDS client) or at least a first-party key. Document both in the README.

**CLI (requirement 7.4, "a command"):** `source/scripts/generate.sh <bills_dir> <level1_template.csv> <level2_template.csv> <output_dir>` (and a `.ps1` twin). It uses `curl` to upload each image, triggers the run, polls, and downloads both CSVs into `output/`. It resizes images with ImageMagick when they are larger than 4.5 MB (optional dependency, detected at run time). It prints a summary and runs the validator.

---

## 6. The APEX application (built as APEXlang files in `source/apex/`, imported with SQLcl; world-class, Universal Theme 26.x, Redwood/Iris-style look if available, light + dark, mobile-friendly)

Pages:
1. **Home / Upload:** a drag-and-drop zone plus a camera capture button on mobile (`accept="image/*" capture="environment"`). Client-side preview, EXIF fix, resize and tiles (`bd-upload.js`). A pre-flight banner shows when the API key or model config is missing. A processing stepper (Uploading → Reading bill → Checking numbers → Answering), polled via AJAX callback. Recent bills appear as cards.
2. **Bill Detail** (the showcase):
   - Left: an image viewer with zoom, pan and rotate. Clicking a field highlights its evidence text.
   - Right: **summary hero cards** (Payable within due date, Due date with a countdown, Units, Payable after due date), then a dates and readings strip, **Charges table** and **Taxes table** (type badge, printed label, amount, total row, ✓/⚠ validation chip), meter registers, late-payment tiers, FPA reference, net-metering badge.
   - Tabs: **Explained** (plain-English explanation of each line item, EN/اردو toggle: stretch), **History** (Oracle JET / APEX chart of units with bill/payment bars; summer and winter bands shaded), **Level 1 JSON** (pretty-printed, copy button, schema-valid badge), **Validation** (every check, pass/fail, both-pass comparison), **LLM log**.
3. **Ask:** a chat region with the 12 canonical questions as suggestion chips. Answers show an "Estimate" badge, an expandable "How we calculated this" with the facts, and source chips. Keyboard friendly.
4. **Batch → CSV:** pick a folder (`webkitdirectory`) or several files, plus the two templates (the bundled test templates are the default). Start the run (DBMS_SCHEDULER, **parallel 3** jobs, rate-limit aware). Live progress grid per bill. **Download level1.csv / level2.csv**, and a validation report (10/120 rows, no empty cells, JSON parses, keys complete, order matches the template).
5. **Compare (stretch):** two bills side by side, with deltas on every field and the history overlay.
6. **Admin:** model config, API key status (set or missing, never shown), connectivity test button, `BD_LLM_LOG` interactive report, export of the trajectory as JSON.

UX rules: the APEX error handling function maps `BD-xxxxx` application errors to friendly messages. No raw ORA- errors reach users. Loading states everywhere. Accessible contrast, ARIA labels, and the number formats `999G999G990D00` and `PKR`. All CSS goes in `bd-app.css` with the `bd-` prefix, and all JS in `bd-app.js` / `bd-upload.js` under a `bd` namespace. Use template components for the summary cards and line-item rows.

---

## 7. Prompts (version them as files in `source/prompts/`, load them into `BD_CONFIG` at install, and log them; Claude Code runs them against the training bills from SQLcl while iterating)

- `extract_system_v1.md`: role, absolute rules (as printed, nulls, no identifiers, no handwriting, the section decides the type, CR negative, subsidies negative), the **five layout cards** from §2, Urdu notes, and evidence requirements.
- `extract_user_v1.md`: "Image 1 is the full bill; images 2–3 are zoomed crops of the same page (top/bottom). The file name hint is `{bill_code}` (provider hint only)." Then the instructions to call `record_bill`.
- `verify_v1.md`: re-read only the listed fields, given the failed checks.
- `router_v1.md`, `answer_system_v1.md`, `polish_v1.md` (keep every number exactly), `explain_lines_v1.md` (EN/UR).

Iterate on the prompts against the 5 training bills until `BD_TEST` shows ≥ 98% field accuracy on the fixtures. Then run on the 10 test bills **once the code is frozen**, review the output for sanity (not to edit it), and regenerate only through code changes.

---

## 8. Repository layout (map it to the required submission structure)

The current folder **is** the repository and becomes `your-submission/` when zipped or pushed. Move the existing APEXlang export into `source/apex/` **after** the round-trip test in §0.3 has passed, then run that test again from the new path.

```
<this folder>/                      = your-submission/
├── CLAUDE.md                       standing rules (§0.4), current status, next steps
├── .gitignore                      .env, *.log, wallets, data/**/output scratch
├── data/                           bills + templates (inputs; keep test bills untouched)
├── output/
│   ├── level1.csv                  10 rows, generated
│   └── level2.csv                  120 rows, generated
├── source/
│   ├── README.md
│   ├── .env.example                DB_CONNECT=//host:port/service  DB_USER=BILLCLG  DB_PASSWORD=your-password-here
│   │                               APEX_APP_ID=…  APEX_WORKSPACE=…  ORDS_BASE_URL=https://…/ords/billclg
│   │                               ORDS_CLIENT_ID=your-client-id  ORDS_CLIENT_SECRET=your-secret-here
│   │                               MODEL_PROVIDER=anthropic  EXTRACT_MODEL=claude-sonnet-5-5
│   │                               VERIFY_MODEL=claude-opus-5-5  CHAT_MODEL=claude-haiku-5-5
│   │                               ANTHROPIC_API_KEY=your-api-key-here   (every variable the code reads)
│   ├── apex/                       the APEXlang application (source of truth) + static files
│   ├── db/                         00_admin_prereqs.sql (DBA), 01_ddl.sql, 02_packages/*.pks|*.pkb,
│   │                               03_ords_module.sql, 04_seed_config.sql, 05_jobs.sql, 99_uninstall.sql
│   ├── prompts/                    versioned LLM prompt files (loaded into BD_CONFIG/BD_PROMPT at install)
│   ├── scripts/                    install.sh|.ps1 (SQLcl: reads .env → Web Credential → db/* → import app → ORDS)
│   │                               generate.sh|.ps1 (folder → CSVs via ORDS), validate_csv.sql, export_app.sh
│   ├── tests/                      fixtures/*.json (TRAINING bills only), BD_TEST package runner
│   ├── docker/                     compose for Oracle AI Database Free + ORDS/APEX, so judges can reproduce
│   └── docs/ai-trajectory/         this brief, coding-agent prompt log, LLM API prompts, BD_LLM_LOG export,
│                                   Claude Code session transcripts
└── demo/demo.mp4                   ≤ 3 min (optional, encouraged)
```

**README must have:** runtime versions (APEX, ORDS, DB, SQLcl, JDK), exact install commands (`scripts/install.sh`), how to open the app (URL, plus demo login if any), the exact command to generate both CSVs from a folder (`scripts/generate.sh data/test/bills data/test/csv/level1.csv data/test/csv/level2.csv output`), the **AI usage** section (models and API used by the solution; AI coding tools = Claude Code with the model named; OCR = "none"; prohibited services = "none"), design decisions (including the ambiguity rules in §2), known limitations, and a **public URL**.

**Reproducibility is the biggest risk for an APEX entry, because judges may not have Oracle.** Mitigate it with: (a) a public URL where the user can host one (ask them; e.g. an OCI Always Free Autonomous AI Database with APEX: then the install script must also work there), (b) the Docker compose, (c) the one-command install script.

**Final CSV validator (`validate_csv.sql` + an app page):** row counts 10/120; the order and the `bill_id`/`question_id`/`question` text match the template byte for byte; every json cell parses (`IS JSON`), has all 19 keys in order and numbers that are not strings; no empty cell; UTF-8; quoting is correct (round-trip parse).

---

## 9. Schedule (today is Friday 04-Dec, evening PKT; deadline Sunday 06-Dec 23:59 PKT)

**Friday night:** discovery report (§0.3); `CLAUDE.md`; admin prereqs handed to the user if needed; Web Credential; `01_ddl.sql`; `BD_LLM` gateway with `BD_LLM_LOG`; a first forced-tool vision call on `KESC_0008`, run from SQLcl. *Exit criterion: raw extraction JSON stored for all 5 training bills.*

**Saturday:**
- AM: normaliser and parsers (unit-tested), `BD_VALIDATE`, Pass-2 re-read, `BD_L1` exact JSON, training fixtures, `BD_TEST` accuracy report → tune the prompts to ≥ 98% on training fixtures.
- PM: `BD_ANALYTICS` + the 12 builders + tests; `BD_CSV` + template loading; scheduler batch with APEX session handling; ORDS module + `generate.sh`. *Exit criterion: first full `output/` generated from the test bills; the validator passes.* Then **write the README and `.env.example`, and tell the user to submit this version Saturday night as a safety net.**

**Sunday:**
- AM: APEX pages 1–4 in APEXlang (import, check, commit after each page), `bd-app.css`/JS, the error-handling function, chat with router + grounded answers.
- Early PM: stretch goals in this order: history chart → line-item explanations EN/اردو → compare → public deployment.
- Late PM: install script tested from scratch on a clean schema if possible (`99_uninstall.sql` → `install.sh`), Docker compose, trajectory export, regenerate `output/` with the frozen code, validator, checklist. Give the user a **demo script** (start app → upload → details → 3 questions → generate CSVs, ≤ 3 min). **Final submission by 20:00–21:00 PKT**, then stop changing things.

---

## 10. Definition of done

- [ ] `output/level1.csv` (10 rows) and `output/level2.csv` (120 rows) were generated by code, in template order, with no empty cells, valid JSON and correct quoting
- [ ] Every Level 1 key is present; nulls are used where values are unreadable or redacted; no personal identifiers anywhere
- [ ] Level 2 answers have code-computed numbers, a named window or months, labelled estimates, stated interpretations, and "not shown on the bill" where it applies
- [ ] The app: upload with the image visible, extracted details, free-form Q&A, folder → CSVs (button **and** CLI), clear errors for unreadable image, missing key and model errors
- [ ] The app's APEXlang source in the repo matches the app in the DB (export again and diff before the final commit)
- [ ] README, `.env.example` with every variable, no secrets committed (`git grep` for the key prefix and the password)
- [ ] AI trajectory: this brief, prompt log, LLM API prompts, `BD_LLM_LOG` export, Claude Code transcripts
- [ ] Demo ≤ 3 min; a ZIP that opens cleanly or a public GitHub repo; submitted before Sunday 23:59 PKT

**Start now with §0.3 (discovery). Ask me only for what blocks you: the DB connection, a DBA action, or missing files.**
