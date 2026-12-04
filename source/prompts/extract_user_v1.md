<!-- prompt: extract_user_v1 | model key: EXTRACT_MODEL | placeholders: {bill_code}, {image_count} | sent as the text block AFTER the image blocks in the user turn -->
You are given {image_count} image(s) of one electricity bill.

- Image 1 is the full bill page.
- Images 2 and 3 (if present) are zoomed crops of the same page: image 2 is the top part and image 3 the bottom part. They overlap by about 15%, so a line near the middle can appear in both crops. It is still one line: record it once.
- Use image 1 to see the layout and which block each line belongs to. Use the crops to read small digits.

The file name is `{bill_code}`. Use it only as a hint for the provider (`KESC_…` = KE, `IESCO_…` = IESCO, `LESCO_…` = LESCO). Everything else must come from what is printed on the bill. If the printed bill clearly shows a different provider, follow the bill and say so in `reading_notes`.

Classify the layout family, apply its card, run the self-check, and then call `record_bill` once with every key present. Values are as printed, `null` (with a `null_reason`) when a value is not printed, hidden or unreadable, and no personal identifiers anywhere.
