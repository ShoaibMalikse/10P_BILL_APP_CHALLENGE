# Coding-agent prompt and decision log

Tool: Claude Code (desktop app), model Claude Opus 5.5 (`claude-opus-5-5`).

## 2026-12-04 (Fri)

**Prompt 1.** `/init`: create CLAUDE.md for the folder, which at that point held only the participant guide and the bill data.

**Prompt 2.** The full build brief (saved verbatim in `build-brief.md`). It asks for discovery first (§0.3), then a build on APEX 26.x, ORDS and Oracle AI Database 26ai in schema `BILLCLG`.

Decisions during discovery:
- The APEXlang export found at the repo root is app 102, alias `UTILITY-BILL-DECODER`, built on the APEXlang metadata model `26.2.0+3479` with Universal Theme and the Iris style. It stays at the root until the round-trip test passes (brief §8), then moves to `source/apex/`.
- The bills and templates arrived under `Challenge Docs/`. They were moved, unmodified, to `data/` as the brief's layout requires.
- SQLcl 26.1.2 on this machine fails with "Unable to establish loopback connection" (a JDK 17 Unix-domain-socket temp-path issue). The fix is `JAVA_TOOL_OPTIONS=-Djdk.net.unixdomain.tmpdir=<short path>`, recorded in CLAUDE.md.
- `apex import` / `apex validate` / `apex export -exptype APEXLANG` are the documented APEXlang commands in this SQLcl version.

**Prompt 3.** Mid-task, the user asked: "use your intelligence that you are so famous for. create a world class multi agent setup which will do multiple tasks at a time a save time. first go online and read most practical, logical and intelligent agentic setup and do it here as well."

Research read: Anthropic's "How we built our multi-agent research system" (orchestrator-worker; detailed delegation briefs with objective, output format, tools and boundaries; effort scaling; about 15x token cost), and Claude Code subagent guides (project-scoped agents in `.claude/agents/`, one clear objective per agent, isolated contexts, the orchestrator keeps summaries only).

Setup decisions:
- This session is the orchestrator. Five project subagents are defined in `.claude/agents/`: `bd-db-engineer`, `bd-apex-ui`, `bd-prompt-engineer`, `bd-fixture-author` and the read-only `bd-verifier`.
- File-ownership partitioning instead of git worktrees. All workers share one DB schema and one APEX app, and worktrees would not isolate those, so each worker owns distinct files and DB objects. Only `bd-apex-ui` imports the app.
- Workers never commit. The orchestrator verifies, then commits after each wave.
- Waves contain only independent tasks.
  - Wave 1: DDL + parsers, extraction prompts + tool schema, training fixtures, app shell.
  - Wave 2 (after contracts land): LLM gateway + extraction pipeline, analytics + Q&A builders, real pages.

Also during discovery:
- SQLcl 26.1.2 failed with INVALID_VERSION on APEX 26.2 APEXlang. The user approved downloading SQLcl 26.3.2.
- The ACL script failed with ORA-24244, because `resolve` can't carry a port. Fixed, then run with the user's approval. HTTPS to api.anthropic.com now returns 401 without a key, as expected.
- The APEXlang round trip (edit → validate → import → export → diff) is byte-identical.

## 2026-12-04: token budget and the Gemini provider

User prompts (paraphrased):
- "reduce the agent uses. saving tokens is top priority and use models smartly so that they don't reach weekly limit early"
- "what are my free alternatives for API?", then "ok i have added Gemini API Key in .env and i agree with your recommendation."

Decisions:
- Token policy: at most one subagent at a time, Sonnet by default, small work inline, no separate verifier agent (CLAUDE.md "Token budget policy").
- **Provider switch instead of a rewrite.** BD_LLM keeps one Anthropic-shaped request/response contract. With `MODEL_PROVIDER=gemini`, `http_call` translates the request to Gemini `generateContent` (system → systemInstruction, image blocks → inline_data, tool → functionDeclarations with `parametersJsonSchema`, so no schema conversion is needed) and translates the reply back (functionCall → tool_use, finishReason → stop_reason, usage). Callers (BD_PIPELINE, BD_QA, BD_BATCH) did not change. `bd_llm.set_provider('anthropic'|'gemini')` copies the provider's model keys into EXTRACT/VERIFY/CHAT_MODEL.
- Gemini allows a forced function call, so tools use `functionCallingConfig.mode = ANY` (the Claude 5.5 rule against forced tool_choice applies only to Anthropic).
- Gemini counts thinking tokens toward `maxOutputTokens`, so the adapter adds `GEMINI_THINKING_HEADROOM` (8192). Bills are sent with `mediaResolution = MEDIA_RESOLUTION_HIGH`.
- Model ids came from probing the models list with the key, not from memory. On the free tier Pro returns 429 (no quota), `gemini-2.5-*` is closed to new keys, and Flash sometimes returns 503 or times out. Chosen: `gemini-3.5-flash` for extraction and re-read, `gemini-flash-lite-latest` for chat and as a one-time fallback when Flash is busy.
- Free-tier inputs may be used by Google to improve its products. Training/test bill images are public challenge data, but this is disclosed in the README.
- First live run: KESC_0008 through ORDS → 12/12 validation checks pass on pass 1, 18/18 Level 1 keys match the hand-checked fixture.
- Bug found by that run: an ORDS handler read `:body` twice (ORDS allows one read), so uploads arrived empty. Fixed by reading it into a local BLOB once.

## 2026-12-05: public app and first full test-bill run

- The user made the app public in App Builder (a no-authentication scheme). Per standing rule 1, the app was exported and the APEXlang files synced before any further edit.
- Browser testing without a login found and fixed: Dynamic Content regions that `return`ed HTML (PLS-00372), the Ask form nested inside the APEX page form, number formatting, preflight pinging the API on every pooled session, and test fixtures showing in the UI lists.
- First `generate.ps1` run on the 10 test bills (run 44): 10/10 extracted by `gemini-3.5-flash` on the first pass. Two LESCO bills errored in the PL/SQL answer builders: Q3 divided by an FPA-reference unit count of 0. Fixed generically (0 units → no per-unit rate is stated), and `answer_all` now isolates each question, so one failing builder cannot cost the other 11 answers. The CSVs were rebuilt from stored data (no new LLM calls): 10/120 rows, validator 18/18 PASS. Bill consistency checks: 0 fail; 4 warnings, all on IESCO bills, kept as printed (design rule 7).
- `generate.ps1` fix: the curl config with the OAuth secret now goes through a BOM-free temp file (Windows PowerShell piping added a BOM that curl rejected).

## 2026-12-05: README, installer and trajectory export

User prompts: "README and install script", then "Trajectory export".

Decisions:
- `install.ps1` does the whole install in one command and is re-runnable. Secrets come from `.env` and go only into APEX Web Credentials or a temporary SQL file that is deleted afterwards.
- `BD_LLM_LOG` is exported by code (`python source/scripts/export_llm_log.py`), so it can be refreshed after any later run. Full prompt texts and EXTRACT/VERIFY request bodies are not repeated: each row carries the prompt name, version and SHA-256, and the prompts are versioned in `source/prompts/`. Images were never logged. Gemini's opaque `thoughtSignature` blobs are dropped. As a safety net, digit runs of 9 or more and key-like strings are masked. The check found no bill identifiers (the `record_bill` schema has no identifier fields); the 29 masked values were Gemini function-call ids.
- The log includes the failed calls (rate limits, missing-key tests) as well as the successful ones, so the trajectory shows the real path.

## 2026-12-06: card fix and hosted-APEX install

User prompt: fix the Bill Detail card text overflowing its card; give DDL for every DB object so the app can run on an oracleapex.com workspace (the app can be imported there, but not via SQLcl); then prepare the GitHub repo.

Decisions:
- The stat-card values scale with the card width (CSS container query units with a `clamp`). The cause was a monospace "PKR 1,910.00" in a narrow card. While checking, the page heading showed "Breadcrumb" (the region title). The title bar now uses the current breadcrumb entry.
- The hosted-workspace scripts are **generated** from the same `source/db` files (`build_cloud_install.py`), not hand-copied, so the two installs cannot drift. SQLcl-only lines are dropped and `exec` becomes an anonymous block.
- Made portable rather than forked: the HTTPS wallet is a config key (`HTTP_WALLET_PATH`: `system:` locally, `INSTANCE` on a hosted instance). DBMS_CRYPTO is called dynamically with a chained-SHA-256 fallback, so `BD_CORE` compiles without the grant. The template loader checks file hashes only when SHA-256 is real. `APP_ID` is looked up by the app alias after import.
- The generated scripts were run end to end on the local schema: 0 compile errors, 114/114 unit tests, live ping OK.
