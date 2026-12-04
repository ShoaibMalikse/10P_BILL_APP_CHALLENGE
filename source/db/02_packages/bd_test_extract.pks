create or replace package bd_test_extract
authid definer
as
    ----------------------------------------------------------------------------
    -- BD_TEST_EXTRACT  --  no-LLM end-to-end test of the normaliser,
    --                      validation and Level 1 builder on the 5 TRAINING bills.
    --
    -- Driven by the generated script (synthetic record_bill tool inputs built
    -- from source/tests/fixtures by source/tests/build_tool_inputs.py):
    --   ./source/scripts/sql.ps1 -File source/tests/tool_inputs/run_extract_test.sql
    -- which calls reset, run_case per bill, test_merge_verify and summary.
    --
    -- Per bill: creates / reuses BD_BILL 'TRAIN_<code>' (no image), stores the
    -- tool input as BD_EXTRACTION pass 1, runs BD_EXTRACT.persist_tool_input,
    -- BD_VALIDATE.run and BD_L1.store, then compares the Level 1 JSON with the
    -- fixture's level1 field by field (18 fields; charges / taxes compared
    -- element by element), checks key order, single-line byte stability and
    -- JSON_EQUAL, and prints the validation flags.
    ----------------------------------------------------------------------------

    procedure reset;

    -- returns the bill_id of 'TRAIN_<p_bill_code>', creating the row if needed
    function ensure_bill(p_bill_code in varchar2) return number;

    procedure run_case(
        p_bill_code   in varchar2,         -- e.g. KESC_0008
        p_family      in varchar2,         -- expected layout family
        p_tool_input  in clob,
        p_expected_l1 in clob
    );

    -- merge_verify scenarios on TRAIN_KESC_0008 (needs run_case for it first);
    -- restores the pass-1 state afterwards
    procedure test_merge_verify;

    -- accuracy table + 'BD_TEST_EXTRACT SUMMARY: n passed, m failed'
    procedure summary;

end bd_test_extract;
/
