create or replace package bd_extract
authid definer
as
    ----------------------------------------------------------------------------
    -- BD_EXTRACT  --  normaliser: record_bill tool_input JSON -> BD_ rows
    --                 (brief §3.2 steps 3 and 5). No LLM calls here; the
    --                 vision passes (process_bill) are added by the LLM worker.
    --
    -- Contract with record_bill.tool.json / extract_system_v1:
    --   * the *_text / printed_text fields are AUTHORITATIVE for numbers and
    --     dates: they are re-parsed with BD_PARSE; the model's normalised value
    --     is the fallback. Any disagreement is flagged (BD_FIELD.flag for
    --     scalar fields, BD_BILL.flags_json.extract_flags for every path).
    --   * subsidy charge lines are forced negative.
    --   * zero / blank charge and tax lines (and a KE 'Net Metering Benefit' or
    --     LESCO 'UNITS CONSUMED' line placed in the charges block) are stored
    --     with include_in_l1 = 'N' (kept for the UI, never in Level 1).
    --   * arrears '<amount> / <n>' -> amount before the slash (decision 6).
    --   * KE bar-chart periods are checked against bill_month: the last bar is
    --     the bill month; a bar whose month name matches its position gets the
    --     position's year (flagged if the model said otherwise).
    --
    -- Where things are stored:
    --   BD_FIELD (16 scalar fields: value_text = printed text for numbers and
    --     dates, the value itself for provider / tariff; value_num; value_date
    --     (bill_month = 1st of month); evidence (+ null reason); confidence;
    --     flag; source_pass), BD_METER_REGISTER, BD_CHARGE_LINE, BD_TAX_LINE,
    --   BD_HISTORY (history -> source 'bar-chart' | 'table'; KE payments ->
    --     source 'payment-panel'), BD_LATE_TIER, BD_FPA_REF,
    --   BD_BILL.layout_family / provider / quality_json / status = EXTRACTED,
    --   BD_BILL.extract_json = the (merged) tool input as received: this is
    --     where summary_lines, payments, subsidy_note, redacted_fields,
    --     net_metering_indicators, customer_type, category, tariff_category,
    --     connection_status, percent_split, late_payment.not_to_be_paid and
    --     reading_notes live (read them with JSON_VALUE / JSON_TABLE),
    --   BD_BILL.flags_json = {"pass_no":n,"extract_flags":[{"path","flag"}]}
    --     (BD_VALIDATE.run later adds the checks and keeps extract_flags).
    --
    -- Error codes: BD-00301 tool input is not a JSON object
    --              BD-00302 bill not found
    --              BD-00303 merge_verify without a pass-1 extraction
    ----------------------------------------------------------------------------

    -- Normalise one tool input into the detail tables of p_bill_id.
    -- Re-runnable: deletes all normalised rows of the bill, then inserts.
    -- Does not write BD_EXTRACTION (the caller logs the raw pass) and does
    -- not commit.
    procedure persist_tool_input(
        p_bill_id    in number,
        p_pass_no    in number default 1,
        p_tool_input in clob
    );

    -- Merge a verification (pass 2) tool input into the bill (brief §3.2
    -- step 5). Only the paths listed in $.reread_fields are taken from pass 2
    -- ('fields.<name>' or a top-level key such as 'charge_lines', 'history',
    -- 'late_payment'; '$.' prefixes and '[...]' suffixes are ignored).
    -- Per path: same value -> accepted (pass-2 confidence / evidence);
    -- different -> the value whose BD_VALIDATE checks pass is kept; if
    -- neither passes, the pass-2 printed value is kept and flagged.
    -- Re-persists the merged JSON; fields taken from pass 2 get source_pass 2.
    -- Does not commit. Call BD_VALIDATE.run afterwards.
    procedure merge_verify(
        p_bill_id          in number,
        p_pass2_tool_input in clob
    );

    -- Printed amount -> number, as the normaliser does it: BD_PARSE.to_amount
    -- after stripping a unit suffix (kW, kWh, units); with p_age_suffix = 'Y'
    -- also '39411 / 2' -> 39411.
    function printed_number(p_text in varchar2, p_age_suffix in varchar2 default 'N') return number;

end bd_extract;
/
