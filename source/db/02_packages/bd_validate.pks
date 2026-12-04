create or replace package bd_validate
authid definer
as
    ----------------------------------------------------------------------------
    -- BD_VALIDATE  --  arithmetic and consistency checks on the normalised rows
    --                  of one bill (brief §3.2 step 4). Checks ONLY flag; they
    --                  never change a value.
    --
    -- Check status:
    --   pass  |diff| < 0.005
    --   warn  0.005 <= |diff| <= 1 PKR (printed rounding; kept, shown, not re-read)
    --   fail  |diff| > 1 PKR, or a logical check (dates, history) is false
    --   skip  an input of the check is null / not applicable to the family
    --   review  a Level 1 field read with confidence 'low' (sent to the re-read)
    --
    -- Result JSON (also persisted to BD_BILL.flags_json by run):
    --   {"bill_id":n,"layout_family":"A","tolerance":1,"ok":true|false,
    --    "fail_count":n,"warn_count":n,"review_count":n,
    --    "checks":[{"id":"charges_sum","status":"pass","message":"...",
    --               "fields":["charge_lines","fields.total_charges"],
    --               "expected":2860.62,"actual":2860.62,"diff":0}, ...],
    --    "failed_fields":["fields.total_charges", ...],
    --    "extract_flags":[{"path":"fields.arrears","flag":"..."}, ...]}
    --   extract_flags are carried over from BD_EXTRACT (normaliser warnings).
    --
    -- Check ids: readings_units, charges_sum, taxes_sum, charges_taxes_bill (A),
    --   net_taxes_bill (B/C/E), bill_fpa_arrears_payable (B/C/E),
    --   payable_after_ge_within, issue_after_reading, due_after_issue,
    --   bill_month_dates, history_unique:<src>, history_gaps:<src>,
    --   history_last_bar (KE bar chart), history_window (table),
    --   low_confidence:<field>
    ----------------------------------------------------------------------------

    c_tolerance constant number := 1;       -- PKR / units

    -- Computes all checks; does not write anything.
    function evaluate(p_bill_id in number) return clob;

    -- evaluate + persist to BD_BILL.flags_json; status EXTRACTED -> VALIDATED.
    -- Returns the result JSON (CLOB holding a JSON object). Does not commit.
    function run(p_bill_id in number) return clob;
    procedure run(p_bill_id in number);

    -- JSON array of the paths to re-read in the verify pass (fail + review
    -- checks), e.g. '["charge_lines","fields.total_charges"]'; '[]' if none.
    function failed_fields(p_bill_id in number) return varchar2;

    -- Text for the {failed_checks} placeholder of verify_v1: one bullet per
    -- fail / review check with its paths and message. Null if none.
    function failed_checks_text(p_bill_id in number) return clob;

    -- Number of 'fail' checks that name p_path (e.g. 'fields.total_charges',
    -- 'charge_lines'). Used by BD_EXTRACT.merge_verify.
    function fail_count(p_bill_id in number, p_path in varchar2) return pls_integer;

end bd_validate;
/
