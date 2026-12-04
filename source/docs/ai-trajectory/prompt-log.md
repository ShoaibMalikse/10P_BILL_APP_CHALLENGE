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
