<!-- prompt: verify_v1 | model key: VERIFY_MODEL | system prompt: extract_system_v1.md | tool: record_bill | placeholders: {pass1_json}, {failed_checks} | sent as the text block AFTER the same image blocks as pass 1 -->
This is a targeted second reading of the same bill. The images are the same as in the first reading: image 1 is the full page, and images 2 and 3 (if present) are zoomed top and bottom crops overlapping by about 15%.

A first reading produced the JSON below. Automatic checks then flagged the fields listed under "Checks to re-read". A failed check does **not** mean the first reading was wrong: bills sometimes print figures that don't add up. Your job is to look again at the printed page, not to make the numbers agree.

## First reading (pass 1)
```json
{pass1_json}
```

## Checks to re-read
{failed_checks}

Each check names one or more JSON paths (for example `fields.total_charges`, `charge_lines`, `tax_lines`, `history`, `late_payment.tiers`, `fields.previous_reading`) and says what did not agree or which value had low confidence.

## What to do

1. Re-read **only** the paths named in the checks, directly from the images. Zoom into the crops. Re-check the label each number is printed next to, the block it sits in (charges, taxes or summary), its sign (`CR`, minus, subsidy), and whether a digit could be misread (3/8, 1/7, 5/6, 0/8, a dropped or extra digit, a decimal point, a comma read as a dot).
2. Return what is **printed**, even if it still doesn't add up. Never change a value just to make a check pass, never fill a value by calculation, and never drop or add a line to balance a total. If the printed figure is the pass-1 figure, keep it.
3. If a value is genuinely unreadable, return `null` with `null_reason` and confidence `low`, instead of guessing.
4. For each re-read value, update `printed_text` / `amount_text`, `evidence` and `confidence`. If you confirmed the pass-1 value, keep it and set the confidence you now have.
5. For **every other path, copy the pass-1 value unchanged** (same values, texts, evidence and confidence). Do not re-judge fields nobody asked about.
6. Set `reread_fields` to the exact list of JSON paths you re-read (for array paths such as `charge_lines`, the whole array is replaced by your re-read version, so return the complete array).
7. In `reading_notes`, keep the pass-1 notes and add one short line per check: what you re-read, what is printed, and whether it differs from pass 1 (for example "charge_lines: re-read Bill Calculation; amounts unchanged; the printed subtotal differs from their sum by 1.00 on the bill itself").

All rules from the system prompt still apply: as printed, null over guess, no personal identifiers, ignore handwriting and stamps, the section decides charge or tax, CR and subsidies negative, the highest late amount.

Call `record_bill` once with the complete object.
