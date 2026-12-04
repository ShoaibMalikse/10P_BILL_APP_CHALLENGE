# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project

This is an entry for the **10Pearls AI App Challenge 001: Utility Bill Decoder**. The deadline is **Sun 2026-12-06 23:59 PKT**. Aim to submit a complete version by 20:00.

The app reads K-Electric, LESCO and IESCO bill images, extracts Level 1 JSON, answers 12 fixed Level 2 questions, and produces `output/level1.csv` (10 rows) and `output/level2.csv` (120 rows).

It runs on Oracle APEX 26.2, which supports APEXlang, with ORDS and Oracle AI Database 26ai. Parsing schema: **`BILLCLG`**. APEX app ID **102**, alias `UTILITY-BILL-DECODER`, Universal Theme with the Iris style.

- The full build brief is in `source/docs/ai-trajectory/build-brief.md`. **Read it before any feature work.** It holds the architecture, the provider layout cards, the ambiguity decisions, the Q1–Q12 builder specs and the schedule.
- The official participant guide is in `data/AI App Challenge — Participant Guide.docx`.

## Standing rules

1. **The APEXlang files are the source of truth for the app.** The loop is: edit the files → `apex validate` → `apex import` with SQLcl → check the DB views (`apex_application_pages`, etc.) → open the page and confirm. If the user changes anything in App Builder, **export again before editing the files**, so their work is never overwritten. Import after each logical change, not after every line. Commit after each green step.
2. **Every DB object is a re-runnable, versioned script** in `source/db/` (`create or replace`, guarded DDL). No object may exist only in the DB. Prefix every object with `BD_`.
3. **Deliver complete files, never fragments:** whole package specs and bodies, whole JS and CSS files.
4. **CSS and JS:** use one stylesheet, `bd-app.css`, with the `bd-` prefix. Add only net-new rules, with no inline styles and no parallel class systems. Page or template-component work always comes with its CSS. JS goes in `bd-app.js` / `bd-upload.js` under a `bd` namespace. Both are application static files, referenced as `#APP_FILES#`.
5. **The LLM reads; PL/SQL calculates.** Every Level 2 number is computed in code. Verify each milestone end to end on the training bills. For UI work, check the browser console and network calls.
6. **Never hard-code results.** No value read from a **test** bill may appear in code, prompts, fixtures or seed data. Hand-checked fixtures are allowed for **training** bills only. Both CSVs come from code only, because the organisers may re-run it. Never edit files under `data/test/`.
7. **Secrets:** the Anthropic key lives in an APEX Web Credential (`BD_ANTHROPIC`), which the install script creates from `.env`. DB and API secrets go only in `.env` (git-ignored) or a SQLcl saved connection. Never echo them into files, logs or commits.
8. **The AI trajectory is a deliverable.** Keep `source/docs/ai-trajectory/` current with the brief, a log of the user's key prompts and the decisions made (`prompt-log.md`), every LLM prompt file, and a `BD_LLM_LOG` export. At the end, remind the user to copy the Claude Code transcripts there.
9. Make small git commits with clear messages, one after each green step.

## Level 1 and Level 2 scoring rules (summary; the brief §1 is authoritative)

- **Level 1:** all 19 keys always present, in a fixed order. Values are taken as printed, with no recalculation. Numbers are JSON numbers. A `CR` suffix means negative, and subsidies are negative. Use `null` when a value is unreadable or redacted; a correct null scores. Use `[]` for an empty list. The section a line is printed in decides whether it is a charge or a tax. If only a combined tax amount is printed, use `taxes: []` and put the amount in `total_taxes`. `payable_after_due_date` is the highest late amount. Never output identifiers (name, address, CNIC, account, reference, consumer or meter number). `KESC_*` file names mean provider `"KE"`.
- **Level 2:** answers use only what the bill shows. Numbers are computed in code. Estimates are labelled with their method, ambiguous readings are stated, missing data is called out, and answers are in English.
- **CSVs:** keep the template's column names and row order. Never change `bill_id`, `question_id` or `question`. Write UTF-8 with RFC-4180 quoting. Each JSON object goes on one line. No cell may be empty.

## Environment and commands

- **SQLcl 26.1.2** is at `C:\Oracle_SqlCl\sqlcl\bin\sql`, with JDK 17. Git Bash is available, but Docker isn't installed.
- **SQLcl quirk on this machine:** SQLcl dies with "Unable to establish loopback connection" unless it gets a short socket temp dir. Always set:
  `$env:JAVA_TOOL_OPTIONS="-Djdk.net.unixdomain.tmpdir=C:\Users\shoaib.hameed\.sqt"`
- Running SQLcl non-interactively:
  - From PowerShell, piping strings into `sql` adds a BOM that breaks the first command. Use `cmd /c "sql -S -name billclg < script.sql"` instead.
  - From Git Bash, stdin redirection fails with "Incorrect function", so use the PowerShell form.
- The local DB is Oracle AI Database Free 26ai (service `FREEPDB1`, port 1521, host `SHOAIB-MALIK`). ORDS also runs locally.
- APEXlang commands (SQLcl `apex` command group):
  - `apex validate -input <dir>`
  - `apex import -input <dir>`
  - `apex export -applicationid 102 -exptype APEXLANG -dir <dir>`
  - `apex list -applicationid 102`
  - `apex export-static-files -woi <ws>`

## Layout (target)

```
data/            train/bills, test/bills, test/csv templates (inputs; test files are read-only)
output/          generated level1.csv, level2.csv
source/apex/     APEXlang app (source of truth); moved here from the repo root after the round-trip test
source/db/       00_admin_prereqs.sql (DBA), 01_ddl.sql, 02_packages/, 03_ords_module.sql, 04_seed_config.sql, 05_jobs.sql, 99_uninstall.sql
source/prompts/  versioned LLM prompts
source/scripts/  install, generate (folder → CSVs via ORDS), validate_csv, export_app
source/tests/    training-bill fixtures + BD_TEST runner
source/docs/ai-trajectory/
```

## Status

Discovery (brief §0.3) is in progress. The DB connection to `BILLCLG` is not yet configured.
