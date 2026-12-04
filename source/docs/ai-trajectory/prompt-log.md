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
