# Utility Bill Decoder

**10Pearls AI App Challenge 001.** The app reads K-Electric, LESCO and IESCO electricity bill images and does three things:

- extracts the Level 1 fields as JSON (18 keys),
- answers the 12 Level 2 questions,
- writes `level1.csv` (10 rows) and `level2.csv` (120 rows) for a folder of bills.

It is built entirely on the Oracle stack: Oracle APEX 26.2 (as APEXlang source files), ORDS and Oracle AI Database 26ai. **The LLM only reads the bill. Every number in an answer is calculated in PL/SQL.**

- **Live app (no login):** http://p1clntirfan.staritcloud.com:81/ords/r/billclg/utility-bill-decoder/home
- **Demo:** [demo/demo.mp4](../demo/demo.mp4)

## Runtime

| Component | Version |
|---|---|
| Oracle AI Database | 26ai (23.26.1); the Free edition is enough |
| Oracle APEX | 26.2.0 (Universal Theme, Iris style) |
| ORDS | 26.3.1 |

**Dependencies:** none outside the Oracle stack. The app and all its logic are APEX pages and PL/SQL packages, with no Python, Node or other packages. It needs an API key for the LLM: a free Google AI Studio key for Gemini (default), or an Anthropic key.

---

## Install

You need an APEX 26.2 workspace on Oracle AI Database 26ai with ORDS. This can be your own installation or a hosted workspace such as apex.oracle.com. The install uses App Builder and SQL Workshop only. All files are in [`source/db/apex_oracle_com/`](db/apex_oracle_com/README.md).

1. **Allow outbound HTTPS to the LLM API** (self-managed database only, once, as a DBA). Run [`source/db/00_admin_prereqs.sql`](db/00_admin_prereqs.sql). It grants the network ACL for `generativelanguage.googleapis.com` and `api.anthropic.com` to the workspace schema. Replace `BILLCLG` in it if your schema has a different name. Hosted APEX instances manage this themselves.
2. **Import the app.** In App Builder > Import, upload `f102.sql`. Choose **Auto Assign New Application ID** if 102 is taken.
3. **Create the database objects.** In SQL Workshop > SQL Scripts, upload and run these in order:
   1. `1_tables.sql`: tables, indexes, triggers and views.
   2. `2_packages_part1.sql`, then `2_packages_part2.sql`: the 18 `BD_*` packages.
   3. `3_config_and_data.sql`: configuration, the versioned LLM prompts and the CSV templates. It ends by listing compile errors, and the list should be empty.
4. **Add the API key.** In Workspace Utilities > Web Credentials > Create:
   - **Name and Static ID:** `BD_GEMINI`. Type the static ID exactly; don't accept the suggested `bd-gemini`.
   - **Authentication Type:** HTTP Header.
   - **Credential Name:** `x-goog-api-key`.
   - **Credential Secret:** your key.
   - **Valid for URLs:** `https://generativelanguage.googleapis.com/`.
   
   The key is never stored in a table.
5. **Check it.** In SQL Workshop > SQL Commands:
   ```sql
   select bd_llm.ping from dual;
   ```
   It should return `OK: ... (HTTP 200 ...)`.
   - **`ORA-29024` (certificate) on a self-managed database:** use the database's certificate store instead of the APEX instance wallet, then run the ping again.
     ```sql
     update bd_config set config_value = 'system:' where config_key = 'HTTP_WALLET_PATH';
     commit;
     ```
   - **Optional:** run `begin bd_test.run_all; end;` for the 114 offline unit tests.

To use Claude instead of Gemini, create the credential `BD_ANTHROPIC` with header `x-api-key`, valid for `https://api.anthropic.com/`. Then run `begin bd_llm.set_provider('anthropic'); end;`, or click **Use Anthropic** on the Admin page.

The SQL Workshop scripts are generated from the versioned sources in `source/db/` (`01_ddl.sql`, `02_packages/`, `04_seed_config.sql`, `06_prompts.sql`, `07_default_templates.sql`). The app source of truth is the APEXlang tree in `source/apex/`. For SQLcl users, `source/scripts/install.ps1` runs the same install in one command, configured from `.env`. [`source/.env.example`](.env.example) lists the variables it reads.

---

## Using the app

Open `https://<host>/ords/r/<workspace>/utility-bill-decoder/home`. **No login is needed.**

| Page | What it does |
|---|---|
| **Upload** | Choose, drop or photograph a bill. The image is shown on screen while a background job reads it, with a live progress stepper. Then the app opens the bill. |
| **Bill detail** | The bill image (zoom and rotate) and summary tiles (payable amounts, due date, units). Dates and readings, and tables of charges and taxes. The validation checks, the Level 1 JSON, and the 12 answers with "Estimate" labels and "How we calculated this" notes. |
| **Ask** | Type a question about the bill. A small model routes it to one of the calculated answers, or gives a free-form answer that may only use the bill's stored facts. |
| **Batch to CSV** | **Generates the results.** Choose a folder of bill images and, optionally, the two template CSVs (without them the bundled challenge templates are used). Start the run and watch each bill's progress. When it finishes, download `level1.csv` and `level2.csv`. The page also shows the CSV checks: UTF-8, row counts and order, `bill_id`/`question_id`/`question` byte-exact, 18 keys per JSON, no empty cells, RFC-4180 round trip. |
| **Admin** | Switch provider (Gemini or Anthropic), test the connection, delete failed uploads, view the configuration, and see recent LLM calls (token counts and latency). |

**Errors are shown in plain language on the page.** This covers an unreadable or unsupported image, a missing API key or Web Credential, a model error or refusal, and an API rate limit. A batch never leaves an empty cell: a bill that can't be read still gets an all-null JSON row and an explicit "could not read" answer.

The submitted `output/level1.csv` and `output/level2.csv` were produced by this batch logic on the 10 test bills (run 44), and they pass every CSV check.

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
BD_BATCH / BD_CSV  ─▶ template-ordered, RFC-4180, byte-exact CSVs (DBMS_SCHEDULER jobs, 3 in parallel)
```

- **One gateway.** `BD_LLM` speaks the Anthropic Messages shape internally. When `MODEL_PROVIDER` is `gemini`, it translates each request to Gemini `generateContent` and each response back. Images become `inline_data`, and the tool becomes a forced `functionDeclarations` call. `finishReason` becomes `stop_reason`, and usage includes thinking tokens. So no caller depends on the provider.
- **Every LLM call is logged** in `BD_LLM_LOG` with the prompt name and version, model, tokens, latency, HTTP status and stop reason. Image data is never logged.
- **Prompts are versioned files** in `source/prompts/`, loaded into `BD_PROMPT`:
  - `extract_system_v1.md` and `extract_user_v1.md`, which hold the five provider layout cards and the ambiguity rules;
  - `record_bill.tool.json`, the extraction schema;
  - `verify_v1.md`, the targeted re-read;
  - `router_v1.md` and `answer_system_v1.md`, used by Ask.

**Accuracy on the training bills:** with `gemini-3.5-flash`, the extraction matches the hand-checked fixtures on **90 / 90 Level 1 fields**. All 60 Level 2 answers have the same numbers as the fixture-based answers. Fixtures exist for the 5 training bills only, and no value from a test bill appears in code, prompts or fixtures.

**Tests:** PL/SQL test packages, run from SQL Commands, for example `begin bd_test_qa.run; end;`.

| Package | Covers | Cases |
|---|---|---|
| `BD_TEST` | Parsers | 114 |
| `BD_TEST_LLM` | LLM gateway and Gemini adapter | 91 |
| `BD_TEST_QA` | The 12 answer builders | 317 |
| `BD_TEST_PIPELINE` | CSVs, runs and error paths | 88 |

---

## AI usage

| What | Used |
|---|---|
| **LLM used by the solution** | **Google Gemini API** (`generativelanguage.googleapis.com`, `generateContent`), the default:<br>• `gemini-3.5-flash` for bill extraction and the targeted re-read<br>• `gemini-flash-lite-latest` for question routing and grounded free-form answers, and as a one-time fallback when Flash is busy |
| Optional alternative (same code, switched on the Admin page) | **Anthropic Messages API:** `claude-sonnet-5-5` (extraction), `claude-opus-5-5` (re-read), `claude-haiku-5-5` (Ask). Not used to produce the submitted CSVs. |
| What the LLM does | Reads printed values into a strict JSON schema, routes Ask questions, and phrases free-form answers from supplied facts. It **never** computes the numbers in Level 1 or Level 2. |
| AI coding tools | **Claude Code**: Claude Opus 5.5 as the orchestrator, with Claude Sonnet 5.5 subagents for the database, APEX and pipeline work. |
| OCR | **None.** Images go straight to the vision model. |
| Other AI or extraction services | **None.** No ready-made invoice or receipt extraction service is used, and no `APEX_AI` or database AI features. |

Privacy note: on Google's free tier, inputs may be used by Google to improve its products. The bills here are public challenge data. For real customer bills, use a paid tier or the Anthropic provider.

## LLM trajectory and prompts

Everything is in [source/docs/ai-trajectory/](docs/ai-trajectory/README.md):

- `build-brief.md`: the plan given to the coding agent.
- `prompt-log.md`: the key coding-agent prompts and the decisions each one led to.
- `transcripts/`: the full coding-agent transcripts.
- `bd_llm_log.jsonl` and its summary: the runtime LLM call history.

The AI API prompts are in [source/prompts/](prompts/).

---

## Design decisions

Each rule applies the same way to every bill. The full text is in `source/docs/design-decisions.md`.

1. **Level 1 has 18 keys**, in the template's fixed order.
   - Values are taken as printed, never recalculated.
   - A `CR` suffix or a minus sign means negative, and subsidies are negative.
   - `null` means unreadable, redacted or not printed. `[]` is an empty list.
   - No identifiers are ever output.
   - A `KESC_*` file name means provider `KE`.
2. **The section decides charge or tax.** A line is a charge if it's printed in the charges block, and a tax if it's printed in the government or tax block. If only a combined tax figure is printed, `taxes` is `[]` and that figure goes in `total_taxes`. `payable_after_due_date` is the highest late-payment amount.
3. **Multi-register meters** (KE peak/off-peak or import registers, LESCO net-metering rows): `previous_reading` and `current_reading` are `null`, because no single reading is printed. `units_consumed` is the printed billed-units figure, or `null` if none is printed.
4. **IESCO/LESCO navy format:** `charges` holds energy, subsidy (if non-zero) and FPA (if non-zero). `total_charges` is `null`, because no matching subtotal is printed. `taxes` is `[]`, and `total_taxes` is the single Taxes figure.
5. **KE Net Metering Benefit** is printed outside the charges subtotal, so it isn't a charge. It's kept as evidence and cited in Q1 and Q11.
6. **Net-metered or zero-due bills:** payable amounts are taken as printed, often `0`. When the after-due-date cell says something like "NOT TO BE PAID", `payable_after_due_date` is `null`.
7. **Arrears with an age suffix** (`39411 / 2`): the amount before the slash is used.
8. **Printed values that don't add up** are kept as printed and flagged by validation, never "fixed".
9. **History windows:** history is stored exactly as printed.
   - Every Level 2 answer states its window: the printed months, with or without the current month. Where the result differs between the two, both are given.
   - Estimates name their method.
   - Missing data is said plainly.

## Known limitations

- **The app is fully public, Admin page included.** Anyone with the link can switch the provider, start LLM calls (using the deployment's API quota) or delete failed uploads. Put Admin behind authentication before using it beyond a demo. The live instance is plain HTTP.
- **Gemini free tier:** rate limits and occasional 503 "high demand" errors. The gateway retries, then falls back once to Flash-Lite, which reads less accurately. Pro models have no free quota.
- **Batch runs use 3 parallel scheduler jobs.** On a database with a low `job_queue_processes`, bills queue for longer. A hosted workspace must be allowed to create scheduler jobs.
- **Hosted workspaces have storage quotas.** Each bill stores its image and the extraction data. Use **Delete failed uploads** on the Admin page, or ask for more storage.
- **Self-checks:** on some IESCO bills the printed units don't equal (current − previous) × MF. The values are kept as printed and shown as warnings.
- **The test bills have no ground truth here.** Accuracy is measured on the 5 training bills only.

## Repository layout

```
data/                 bills + CSV templates (inputs; test files untouched)
output/               level1.csv, level2.csv (generated by the batch logic)
demo/                 demo.mp4
source/apex/          APEXlang application (source of truth) + static files bd-app.css, bd-app.js, bd-upload.js
source/db/            versioned SQL: 00_admin_prereqs (DBA) · 01_ddl · 02_packages/ · 03_ords_module (optional REST API)
                      04_seed_config · 06_prompts · 07_default_templates · 99_uninstall
                      apex_oracle_com/  install files: f102.sql + the SQL Workshop scripts
source/prompts/       versioned LLM prompts + record_bill tool schema
source/docs/          design-decisions.md · ai-trajectory/
source/tests/         training-bill fixtures (training bills only)
source/scripts/       developer tooling, not needed to install or run the app (SQLcl installer,
                      REST-API CSV client, script/prompt generators, log export, demo recorder)
source/.env.example   variables read by the developer tooling
```
