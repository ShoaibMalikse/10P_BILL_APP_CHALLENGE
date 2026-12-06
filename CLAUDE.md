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

- **Level 1:** all 18 keys always present (the brief says "19", but its list has 18), in a fixed order. Values are taken as printed, with no recalculation. Numbers are JSON numbers. A `CR` suffix means negative, and subsidies are negative. Use `null` when a value is unreadable or redacted; a correct null scores. Use `[]` for an empty list. The section a line is printed in decides whether it is a charge or a tax. If only a combined tax amount is printed, use `taxes: []` and put the amount in `total_taxes`. `payable_after_due_date` is the highest late amount. Never output identifiers (name, address, CNIC, account, reference, consumer or meter number). `KESC_*` file names mean provider `"KE"`.
- **Level 2:** answers use only what the bill shows. Numbers are computed in code. Estimates are labelled with their method, ambiguous readings are stated, missing data is called out, and answers are in English.
- **CSVs:** keep the template's column names and row order. Never change `bill_id`, `question_id` or `question`. Write UTF-8 with RFC-4180 quoting. Each JSON object goes on one line. No cell may be empty.

## Environment and commands

- **Use SQLcl 26.3.2** at `C:\Oracle_SqlCl\sqlcl-new\sqlcl\bin\sql.exe`. The older 26.1.2 on PATH cannot validate or import APEX 26.2 APEXlang (INVALID_VERSION).
- The saved connection is `billclg` (the password lives only in SQLcl's connection store). Always connect with `-thin`, because the local Oracle home makes SQLcl pick an incompatible OCI driver otherwise.
- **Run all SQL through `source/scripts/sql.ps1`**. It handles the JDK socket-temp-dir workaround, avoids the PowerShell BOM problem, runs from the repo root, and returns SQLcl's exit code.
  - `./source/scripts/sql.ps1 -File source/db/01_ddl.sql`
  - `./source/scripts/sql.ps1 -Cmd "select 1 from dual;"`
- APEXlang loop (workspace `BILLCLG`, app 102):
  - Validate: `./source/scripts/sql.ps1 -Cmd "apex validate -input source/apex -workspace BILLCLG"`
  - Import: `./source/scripts/sql.ps1 -Cmd "apex import -input source/apex -workspace BILLCLG"`
  - Export: `./source/scripts/sql.ps1 -Cmd "apex export -applicationid 102 -exptype APEXLANG -dir tmp/exp -skipexportdate"`, then diff it against `source/apex`. The `-dir` must be on the D: drive, because exporting across drives fails with "'other' has different root".
- `apex validate` rejects unknown properties, so never guess APEXlang syntax. Copy it from existing `.apx` files, or build the component in App Builder, export it and read the result.
- **APEXlang property names** come from the APEX metadata tables: `APEX_260200.WWV_PE_COMPONENT_TYPES`, `WWV_PE_COMPONENT_PROPS`, `WWV_PE_PROPERTIES` and `WWV_PE_DISPLAY_GROUPS.apexlang_name`. The page file name must match the page alias (e.g. `p00002-bill.apx`). Region slots on the standard template include `body`, `breadcrumbBar` and `fullWidthContent`.
- The app runs at http://localhost:81/ords/r/billclg/utility-bill-decoder/home. ORDS listens on **port 81**. Authentication is Oracle APEX Accounts.
- Versions: APEX 26.2.0, ORDS 26.3.1, DB 23.26.1 (Oracle AI Database 26ai Free), JDK 17.
- The local DB is FREEPDB1 on localhost:1521. BILLCLG has the DBA role. The APEX engine schema is `APEX_260200`. ORDS runs locally.
- Outbound HTTPS to `api.anthropic.com` works with `p_wallet_path => 'system:'` once `source/db/00_admin_prereqs.sql` (already applied) has granted the ACL.
- `APEX_AI.GENERATE` and `APEX_AI.CHAT` in 26.2 support `p_attachments`, `p_tools` and `p_model`.

## Layout (target)

```
data/            train/bills, test/bills, test/csv templates (inputs; test files are read-only)
output/          generated level1.csv, level2.csv
source/apex/     APEXlang app (source of truth)
source/db/       00_admin_prereqs.sql (DBA), 01_ddl.sql, 02_packages/, 03_ords_module.sql, 04_seed_config.sql, 05_jobs.sql, 99_uninstall.sql
source/prompts/  versioned LLM prompts
source/scripts/  install, generate (folder → CSVs via ORDS), validate_csv, export_app
source/tests/    training-bill fixtures + BD_TEST runner
source/docs/ai-trajectory/
```

## LLM provider

`MODEL_PROVIDER` in BD_CONFIG picks the API: `gemini` (free tier, default; credential `BD_GEMINI`) or `anthropic` (credential `BD_ANTHROPIC`). Switch with `exec bd_llm.set_provider('anthropic')`. BD_LLM translates Gemini requests and responses to the Anthropic shape inside `http_call`, so callers never branch on the provider. Gemini model ids were probed with the key: Pro has no free quota, so use Flash / Flash-Lite. Dev helpers: `python source/scripts/process_one.py <image>` (upload and process via ORDS), `python source/scripts/compare_l1.py <bill_id> <code>` (compare with the training fixture).

## Claude API rules for BD_LLM (checked against the claude-api reference, 2026-12-04)

- **No forced tool use.** `claude-sonnet-5-5`, `claude-opus-5-5` and `claude-haiku-5-5` return 400 for `tool_choice` `{type:"tool"}` or `{type:"any"}`. Use `tool_choice:{type:"auto"}` with `record_bill` as the only tool, `"strict": true` on the tool, and a prompt that names the tool. If the response has no `tool_use` block, retry once.
- **No `temperature`, `top_p` or `top_k`.** Opus 5.5 rejects them outright, and Sonnet 5.5 and Haiku 5.5 reject non-default values. Don't send them.
- **Thinking:** adaptive by default. It cannot be disabled on Opus 5.5 or Sonnet 5.5. Control it with `output_config:{effort:...}`; the default is `medium` on Opus 5.5 and Haiku 5.5, `high` on Sonnet 5.5. Read the `tool_use` block from `content[]` and skip `thinking` blocks.
- **No assistant prefill** (400).
- **Always check `stop_reason`** before reading `content`: `tool_use`, `end_turn`, `max_tokens`, or `refusal` (with `stop_details`).
- Parse `tool_use.input` with a JSON parser. Never string-match it.
- Images: base64 with no newlines, about 5 MB each.

## Token budget policy (user priority, 2026-12-04)

**Saving tokens comes first.** The user's weekly limit must last until the deadline.
- **At most one subagent at a time**, and only for a self-contained task too big to do inline (roughly more than 3 files). Small fixes, checks, commits and edits under about 150 lines are done inline by the orchestrator.
- **Model choice:**
  - `bd-db-engineer`, `bd-apex-ui` and `bd-verifier` run on **Sonnet** (set in their frontmatter).
  - Use **Haiku** for read-only lookups.
  - Use Opus only for vision ground truth (`bd-fixture-author`) or prompt design (`bd-prompt-engineer`), and only when it is truly needed.
- **Briefs are short.** Point at files instead of restating them. Workers must not re-read files they have already read, and reports are 25 lines or fewer.
- Prefer resuming an existing worker over starting a new one, because a resumed worker keeps its context.
- Don't run a separate verifier agent. The orchestrator re-runs the test suites itself, which is cheaper.

## Multi-agent workflow

This session is the **orchestrator**. Specialist workers are defined in `.claude/agents/`.
- Each worker **owns a set of files**. Two workers never edit the same file.
- Workers never commit. The orchestrator reviews, runs `bd-verifier`, and commits.
- Only `bd-apex-ui` runs `apex import`. Only `bd-db-engineer` compiles packages it owns.
- The shared contracts are `source/db/01_ddl.sql` and the package specs (`*.pks`). They change only through the orchestrator or the worker that owns them, and any change is announced in the worker's report.
- Work runs sequentially, one worker at a time (see the token policy).

## Status

Feature-complete (2026-12-06). Training bills: 90/90 Level 1 fields; test-bill CSVs generated by run 44 (validator 18/18). App pages 1–5 are browser-tested. The live app runs on a VPS (URL in README). Hosted-APEX install scripts are in `source/db/apex_oracle_com/`, regenerated with `build_cloud_install.py`. Remaining: the demo video (optional), copying the Claude Code transcripts into `source/docs/ai-trajectory/transcripts/`, and the portal submission.
