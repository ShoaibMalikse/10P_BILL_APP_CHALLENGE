# Utility Bill Decoder

**10Pearls AI App Challenge 001.** The app reads K-Electric, LESCO and IESCO electricity bill images and does three things:

- extracts the Level 1 fields as JSON (18 keys),
- answers the 12 Level 2 questions,
- writes `output/level1.csv` (10 rows) and `output/level2.csv` (120 rows).

It is built on Oracle APEX 26.2, as APEXlang source files, with ORDS and Oracle AI Database 26ai. **The LLM only reads the bill. Every number in an answer is calculated in PL/SQL.**

**Demo video (1:45):** [demo/demo.mp4](../demo/demo.mp4). It shows opening the app, uploading a bill, the Level 1 details, two questions, and the batch run that generates both CSVs for the 10 test bills. It was recorded on the live app by `source/scripts/record_demo.py`.

**Live app (no login):** http://p1clntirfan.staritcloud.com:81/ords/r/billclg/utility-bill-decoder/home

| Runtime | Version |
|---|---|
| Oracle APEX | 26.2.0 (Universal Theme, Iris style) |
| ORDS | 26.3.1 |
| Database | Oracle AI Database 26ai Free (23.26.1) |
| SQLcl | 26.3.2 (26.1 cannot import APEX 26.2 APEXlang) |
| JDK | 17 |
| Generate CLI | Windows PowerShell 5.1+ or bash 4+, curl 8 (tested 8.23), Python 3.12 (tested 3.12.10; standard library only) |
| Demo recorder (optional) | `playwright==1.65.3` (see `source/requirements.txt`), Google Chrome, ffmpeg |

Dependencies: the solution runs inside the database (PL/SQL) and APEX. It has no Python or Node package dependencies. `source/requirements.txt` pins the one optional package, used only for recording the demo.

---

## Quick start

### 1. Prerequisites

- **Database and APEX:** an Oracle AI Database 26ai schema, for example `BILLCLG`, with an APEX 26.2 workspace on top of it.
- **ORDS:** running against that database, with the schema REST-enabled by the install step.
- **SQLcl 26.3+.**
- **An LLM API key.** By default this is a free Google AI Studio key (Gemini). An Anthropic key is optional.

### 2. Configure

```powershell
Copy-Item source/.env.example .env
```

Fill these in `.env`:

- **Connection:** `SQLCL_CONN` (a SQLcl saved connection), or else `DB_USER`, `DB_PASSWORD` and `DB_CONNECT`.
- **Paths and workspace:** `SQLCL_BIN`, `APEX_WORKSPACE`.
- **API keys:** `GEMINI_API_KEY` and/or `ANTHROPIC_API_KEY`.
- **Models:** `MODEL_PROVIDER` and the `GEMINI_*_MODEL` / `ANTHROPIC_*_MODEL` names. The install step applies them.
- **CSV command line:** `ORDS_BASE_URL`, `ORDS_CLIENT_ID`, `ORDS_CLIENT_SECRET` (printed by the install) and `ORDS_POLL_TIMEOUT`.

`.env` is git-ignored. The API keys are copied into APEX Web Credentials (`BD_GEMINI`, `BD_ANTHROPIC`) and are never stored in a table or printed.

### 3. Install (one command, re-runnable)

```powershell
./source/scripts/install.ps1
```

The script runs these steps in order:

1. Network ACLs for the LLM APIs and `CREATE JOB` (DBA step)
2. Tables
3. All `BD_*` packages (compiled with 0 errors, or it stops)
4. ORDS module `bd.v1` and OAuth2 client
5. Configuration
6. Prompts
7. Bundled CSV templates
8. Web Credentials from `.env`
9. `apex import` of application 102
10. Smoke test (unit tests and one live LLM call)

Options:

- `-SkipAdmin`: use when a DBA already ran `source/db/00_admin_prereqs.sql`.
- `-SkipApp`: install the database objects only.
- `-OrdsSecret <s>`: set the ORDS client secret. On a first install without it, a secret is generated and printed **once**; copy it, and the printed `ORDS_CLIENT_ID`, into `.env`.

On Linux or macOS, run the same files with SQLcl in this order. Steps 2 to 5 need `set define off`:

1. `@source/db/00_admin_prereqs.sql`, as a DBA.
2. `@source/db/01_ddl.sql`.
3. Every `source/db/02_packages/*.pks`, then every `*.pkb`.
4. `exec dbms_utility.compile_schema(user,false)`.
5. `@source/db/03_ords_module.sql '<secret>'`.
6. `@source/db/04_seed_config.sql`.
7. `@source/db/06_prompts.sql`.
8. `@source/db/07_default_templates.sql`.
9. The Web Credentials: run the PL/SQL block from `source/scripts/set_credential.ps1`.
10. `apex import -input source/apex -workspace <WS>`.

Uninstall: `@source/db/99_uninstall.sql`.

**Hosted APEX (apex.oracle.com), no SQLcl or DBA rights:** import `source/db/apex_oracle_com/f102.sql` in App Builder, then run `1_tables.sql`, `2_packages_part1.sql`, `2_packages_part2.sql` and `3_config_and_data.sql` in SQL Workshop > SQL Scripts, then create the `BD_GEMINI` Web Credential. The step-by-step guide is in [source/db/apex_oracle_com/README.md](db/apex_oracle_com/README.md). The scripts are generated from `source/db` by `python -I source/scripts/build_cloud_install.py`.

### 4. Start and open the app

The app is served by ORDS, so start ORDS if it isn't already running as a service:

```powershell
ords --config <ords-config-dir> serve --port 81
```

Then open `http://<host>:<port>/ords/r/<workspace>/utility-bill-decoder/home`. Locally this is http://localhost:81/ords/r/billclg/utility-bill-decoder/home. The live instance is linked at the top of this file.

**No login is needed.** The app uses a no-authentication scheme on purpose, so judges can try it straight away.

| Page | What it does |
|---|---|
| **Upload** | Drop or photograph a bill. It is resized, EXIF-rotated and cropped into tiles in the browser, read in a background job, and shown with a live progress stepper. |
| **Bill detail** | The bill image (zoom and rotate), summary tiles, charge and tax tables, the validation checks, the Level 1 JSON, and the 12 answers with "Estimate" badges and "How we calculated this" notes. |
| **Ask** | Chat about one bill. A small model routes the question to a calculated answer, or gives a grounded free-form answer that may only use the bill's facts. |
| **Batch to CSV** | Several images plus optional templates: run, watch progress, download both CSVs and see the validator result. |
| **Admin** | The provider switch (Gemini or Anthropic), a connection test, **Delete failed uploads** (frees storage), configuration, and recent LLM calls (token counts and latency; no request bodies). |

### 5. Generate the two CSVs from a folder

```powershell
./source/scripts/generate.ps1 data/test/bills data/test/csv/level1.csv data/test/csv/level2.csv output
```

```bash
source/scripts/generate.sh data/test/bills data/test/csv/level1.csv data/test/csv/level2.csv output
```

The CLI works through the ORDS REST API:

1. Gets an OAuth2 token (client credentials).
2. Creates a run.
3. Uploads the two templates and every image.
4. Starts the run (3 scheduler jobs in parallel).
5. Polls until the run finishes.
6. Downloads `level1.csv` and `level2.csv`.
7. Runs `source/scripts/validate_csv.py`.

The validator checks:

- UTF-8 and row counts.
- `bill_id`, `question_id` and `question` match the template byte for byte, in the same order.
- 18 JSON keys, in order and with the right types.
- No empty cell and no raw `ORA-` text.
- An RFC-4180 round trip.

The submitted `output/level1.csv` and `output/level2.csv` were produced this way (run 44) and pass the validator 18/18:

```powershell
python -I source/scripts/validate_csv.py output/level1.csv output/level2.csv data/test/csv/level1.csv data/test/csv/level2.csv
```

The same run can also be started from the app's **Batch to CSV** page, which is what the demo video shows.

`python source/scripts/download_run.py <run_id>` downloads a finished run's CSVs again. The CSVs are rebuilt from stored data, with no LLM calls.

---

## How it works

```
image ─▶ BD_PIPELINE.process_bill
          1. BD_LLM.call_vision  (record_bill tool, strict JSON schema; full page + 2 zoomed tiles)
          2. BD_EXTRACT          persist every printed value + raw text + confidence (BD_FIELD, lines, history…)
          3. BD_VALIDATE         12 arithmetic/consistency checks (readings×MF=units, Σcharges, Σtaxes,
                                 charges+taxes=current bill, payable after ≥ within, dates, history gaps…)
          4. only if a check fails → targeted re-read of just those fields (VERIFY_MODEL), merge, re-validate
          5. BD_L1               18-key Level 1 JSON, values as printed
          6. BD_QA               12 deterministic answer builders (numbers in PL/SQL via BD_ANALYTICS),
                                 each with window/method notes and "estimate" labels; one failing builder
                                 never costs the other 11 answers
BD_BATCH / BD_CSV  ─▶ template-ordered, RFC-4180, byte-exact CSVs (a bill that cannot be read still gets
                      an all-null JSON row and an explicit "could not read" answer: no empty cells)
```

- **One gateway.** `BD_LLM` speaks the Anthropic Messages shape internally. When `MODEL_PROVIDER=gemini`, it translates each request to Gemini `generateContent` and each response back:
  - images → `inline_data`,
  - the tool → `functionDeclarations` with `parametersJsonSchema` and a forced call,
  - `finishReason` → `stop_reason`,
  - usage, including thinking tokens.

  So no caller depends on the provider.
- **Every LLM call is logged** in `BD_LLM_LOG`: prompt name and version, model, tokens, latency, HTTP status and stop reason. Base64 image data is replaced by `<image N bytes>`.
- **Prompts are versioned files** in `source/prompts/`, loaded into `BD_PROMPT`:
  - `extract_system_v1.md` covers the five provider layout cards (A–E) and the ambiguity rules.
  - `record_bill.tool.json` is the extraction schema.
  - `verify_v1.md` is the targeted re-read.
  - `router_v1.md` and `answer_system_v1.md` are the chat prompts.
- **REST API:** module `bd.v1`, protected by an ORDS OAuth2 client (`bd_cli`, client credentials):
  - `/health`
  - `/bills`, `/bills/:id`, `/bills/:id/process`, `/bills/:id/ask`
  - `/runs`, `/runs/:id`, `/runs/:id/templates`, `/runs/:id/bills`, `/runs/:id/start`
  - `/runs/:id/level1.csv`, `/runs/:id/level2.csv`

### Accuracy on the training bills

On the 5 training bills, with `gemini-3.5-flash`, the live extraction matches the hand-checked fixtures on **90 / 90 Level 1 fields**. All 60 Level 2 answers have the same numbers as the fixture-based answers. Fixtures exist for the training bills only. No value from a test bill appears in code, prompts or fixtures.

### Tests

These are PL/SQL test packages, run from SQLcl:

| Package | What it covers | Cases |
|---|---|---|
| `BD_TEST` | parsers | 114 |
| `BD_TEST_LLM` | gateway, Gemini adapter and live calls | 91 |
| `BD_TEST_QA` | the 12 builders against the training answers | 317 |
| `BD_TEST_PIPELINE` | CSVs, runs and error paths | 88 |
| `source/tests/tool_inputs/run_extract_test.sql` | persistence and validation | 116 |

Example: `exec bd_test_qa.run`.

---

## AI usage

| What | Used |
|---|---|
| **LLM used by the solution** | **Google Gemini API** (`generativelanguage.googleapis.com`, `generateContent`), the default:<br>• `gemini-3.5-flash` for bill extraction and the targeted re-read<br>• `gemini-flash-lite-latest` for question routing and grounded free-form chat, and as a one-time fallback when Flash is busy |
| Optional alternative (same code, `bd_llm.set_provider('anthropic')`) | **Anthropic Messages API**: `claude-sonnet-5-5` (extract), `claude-opus-5-5` (re-read), `claude-haiku-5-5` (chat). Not used to produce the submitted CSVs. |
| What the LLM does | Reads printed values into a strict JSON schema; routes chat questions; phrases free-form answers from supplied facts. It **never** computes the numbers in Level 1 or Level 2. |
| AI coding tools | **Claude Code**, with Claude Opus 5.5 as the orchestrator and Claude Sonnet 5.5 subagents for DB, APEX and pipeline work. The prompts, decisions and transcripts are in `source/docs/ai-trajectory/`. |
| OCR | **None.** Images go straight to the vision model. |
| Other AI or extraction services | **None.** The platform is Oracle APEX, ORDS and Oracle AI Database (no `APEX_AI` or database AI features are used for the results). |
| Prohibited ready-made extraction services | **None** (no Azure prebuilt-invoice, Textract AnalyzeExpense, Mindee or similar). |

Privacy note: on Google's free tier, inputs may be used by Google to improve its products. The bills here are public challenge data. For real customer bills, use a paid tier or the Anthropic provider.

---

## LLM trajectory and prompts

All of this is in [source/docs/ai-trajectory/](docs/ai-trajectory/README.md):

- **The development trajectory:** `build-brief.md` (the plan given to the coding agent) and `prompt-log.md` (the key coding-agent prompts and the decisions each led to).
- **The coding agent's full transcripts:** `transcripts/`.
- **The runtime LLM interaction history:** `bd_llm_log.jsonl` has every API call, and `bd_llm_log_summary.md` sums them up.

The AI API prompts are versioned in [source/prompts/](prompts/).

---

## Design decisions

Each rule applies the same way to every bill. Full text: `source/docs/design-decisions.md`.

1. **Level 1 has 18 keys**, in the template's fixed order. Values are taken as printed, never recalculated. `CR` or a minus sign means negative, and subsidies are negative. `null` means unreadable, redacted or not printed, and `[]` is an empty list. No identifiers are ever output. A `KESC_*` file name means provider `KE`.
2. **The section decides charge or tax.** A line is a charge if it is printed in the charges block, and a tax if it is printed in the government/tax block. If only a combined tax figure is printed, `taxes: []` and that figure goes in `total_taxes`. `payable_after_due_date` is the highest late-payment amount.
3. **Multi-register meters** (KE peak/off-peak or import registers, LESCO net-metering rows): `previous_reading` and `current_reading` are `null`, because no single reading is printed. `units_consumed` is the printed billed-units figure, or `null` if none is printed.
4. **IESCO/LESCO navy format:** `charges` = energy, subsidy (if non-zero) and FPA (if non-zero). `total_charges` = `null`, because no matching subtotal is printed. `taxes` = `[]`, and `total_taxes` = the single Taxes figure.
5. **KE Net Metering Benefit** is printed outside the charges subtotal, so it is not a charge. It is kept as evidence and cited in Q1 and Q11.
6. **Net-metered or zero-due bills:** payable amounts are taken as printed (often `0`). Text such as "NOT TO BE PAID" in the after-due-date cell gives `payable_after_due_date = null`.
7. **Arrears with an age suffix** (`39411 / 2`): the amount before the slash is used.
8. **Printed values that don't add up** are kept as printed and flagged by validation, never "fixed".
9. **History windows:** history is stored exactly as printed. Every Level 2 answer states its window (printed months, with or without the current month). Where the result differs between the two, both are given. Estimates name their method. Missing data is said plainly.

---

## Known limitations

- **No Docker compose.** Reproducing the app needs an Oracle database with APEX 26.2 and ORDS. The public instance above is a VPS with the same stack. A hosted APEX workspace also works through `source/db/apex_oracle_com/`. The live app is plain HTTP on port 81, and anyone with the link uses the deployment's Gemini quota.
- **The app is fully public, Admin page included.** Anyone who can reach it can switch the provider, start LLM calls or delete failed uploads. Put Admin behind authentication before exposing it beyond a demo.
- **Gemini free tier:** rate limits and occasional 503 "high demand" errors. The gateway retries, then falls back once to Flash-Lite, which reads less accurately. Pro models have no free quota.
- **Parallelism:** batch runs use `p_parallel = 3` scheduler jobs. On a database with low `job_queue_processes`, bills queue for longer.
- **Self-checks:** on some IESCO bills the printed units do not equal (current − previous) × MF. The values are kept as printed and shown as warnings.
- **The test bills have no ground truth here.** Accuracy is measured on the 5 training bills only.

## Repository layout

```
data/                 bills + CSV templates (inputs; test files untouched)
output/               level1.csv, level2.csv (generated by code)
demo/                 demo.mp4 (1:45, recorded on the live app)
source/apex/          APEXlang application 102 (source of truth) + static files bd-app.css/js, bd-upload.js
source/db/            00_admin_prereqs.sql (DBA) · 01_ddl.sql · 02_packages/ · 03_ords_module.sql
                      04_seed_config.sql · 06_prompts.sql · 07_default_templates.sql · 99_uninstall.sql
                      apex_oracle_com/ (generated SQL Workshop scripts + f102.sql for a hosted workspace)
source/prompts/       versioned LLM prompts + record_bill tool schema
source/scripts/       install.ps1 · generate.ps1|.sh · validate_csv.py · set_credential.ps1 · sql.ps1
                      download_run.py · process_one.py · compare_l1.py · load_prompts.ps1
                      export_llm_log.py · build_cloud_install.py · export_schema.sql · record_demo.py
source/requirements.txt  pinned optional Python package (demo recorder only)
source/.env.example   every environment variable the scripts read
source/tests/         training-bill fixtures + tool inputs (training bills only)
source/docs/          design-decisions.md · ai-trajectory/ (brief, prompt log, LLM call log, transcripts)
```
