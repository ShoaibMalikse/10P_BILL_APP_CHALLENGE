# AI trajectory

How AI was used to build and run the Utility Bill Decoder.

| File | What it is |
|---|---|
| `build-brief.md` | The build brief written at the start: architecture, provider layout cards, ambiguity decisions, Q1–Q12 builder specs, schedule. |
| `prompt-log.md` | The user's key prompts, in order, with the decisions each one led to. |
| `bd_llm_log.jsonl` | Every runtime LLM call from `BD_LLM_LOG`, one JSON object per line: purpose, model, bill code, run, prompt name/version/hash, tokens, latency, HTTP status, `stop_reason`, errors, and the model's raw response. |
| `bd_llm_log_summary.md` | Calls, tokens, average latency and errors by purpose and model. |
| `transcripts/` | Claude Code session transcripts as JSONL: `main-session.jsonl` (the orchestrator) and `subagents/` (the specialist workers). The DB password, the author's email and the ORDS client ID are replaced with `<password>`, `<user-email>` and `<ords-client-id>`. Nothing else was changed. |

The runtime prompts are versioned in [`source/prompts/`](../../prompts/): `extract_system_v1.md`, `extract_user_v1.md`, `record_bill.tool.json`, `verify_v1.md`, `router_v1.md`, `answer_system_v1.md`. The `prompt_hash` in each log row is the SHA-256 of the prompt text that was sent.

Refresh the log export after a run:

```powershell
python source/scripts/export_llm_log.py
```

Division of work: the LLM only reads the bill (EXTRACT, VERIFY re-read of flagged fields) and routes or phrases free-text questions (ROUTE, ANSWER). Every Level 1 check and every Level 2 number is computed in PL/SQL.
