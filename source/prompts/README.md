# LLM prompts

Every prompt the app sends to a model is a versioned file in this folder. The install loads them into `BD_CONFIG`, and every call is logged in `BD_LLM_LOG`. A change to a prompt is made as a new `_vN` file, never by editing a released version in place.

| File | Purpose | Model config key | Version |
|---|---|---|---|
| `extract_system_v1.md` | System prompt for bill reading: role, absolute rules, normalised-vs-raw contract, the five layout cards (A–E), the four ambiguity decisions, Urdu guidance, self-check. Also the system prompt of the verification pass. | `EXTRACT_MODEL` (pass 1), `VERIFY_MODEL` (pass 2) | v1 |
| `extract_user_v1.md` | Pass-1 user-turn text, sent after the image blocks. Placeholders `{bill_code}`, `{image_count}`. Explains image 1 = full page, images 2–3 = top/bottom crops with 15% overlap; the file name is a provider hint only. | `EXTRACT_MODEL` | v1 |
| `verify_v1.md` | Pass-2 targeted re-read, sent after the same image blocks. Placeholders `{pass1_json}`, `{failed_checks}`. Re-reads only the listed paths, returns what is printed even if it doesn't add up, copies all other paths from pass 1, lists the paths in `reread_fields`. | `VERIFY_MODEL` | v1 |
| `router_v1.md` | Free-form question router for `bd_pipeline.ask`: maps a user question to an intent (Q1–Q12, TAX_SHARE, MONTHS_ABOVE, OTHER). Keyword rules take over if the model is unreachable. | `CHAT_MODEL` | v1 |
| `answer_system_v1.md` | Grounded answer for OTHER-intent questions: may use only the facts JSON and BD_ANALYTICS outputs; numbers not in the facts are flagged. | `CHAT_MODEL` | v1 |
| `record_bill.tool.json` | Tool definition (`name`, `description`, `input_schema`) used by both passes. Superset of Level 1 (brief §3.2 step 2). | `EXTRACT_MODEL`, `VERIFY_MODEL` | v1 |

Planned (later waves): `router_v1.md`, `answer_system_v1.md`, `polish_v1.md`, `explain_lines_v1.md`, all using `CHAT_MODEL`.

## Call notes for `BD_LLM`

- The current Sonnet 5.5 and Opus 5.5 models reject a forced `tool_choice` (`{"type":"tool"}` or `{"type":"any"}`) with HTTP 400. Send `tool_choice: {"type":"auto"}` with only `record_bill` in `tools`. The prompts tell the model to call it once and write no other output. Treat a response without a `tool_use` block as an error and retry once.
- The schema is compatible with strict tool use: every object has `additionalProperties: false`, every key is `required`, and there is no `$ref`, `oneOf` or numeric/length constraint. Adding `"strict": true` to the tool at call time is recommended, once a test call confirms that the schema compiles.
- Do not send `temperature` to Sonnet 5.5 (non-default values return a 400). Control depth with `output_config.effort` instead.
- Image blocks go first in the user turn (full page, then the top crop, then the bottom crop), followed by the text block.
