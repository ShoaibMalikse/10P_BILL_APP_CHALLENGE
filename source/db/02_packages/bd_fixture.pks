create or replace package bd_fixture
authid definer
as
    ----------------------------------------------------------------------------
    -- BD_FIXTURE  --  loads a hand-checked TRAINING fixture
    -- (source/tests/fixtures/<code>.json) straight into BD_BILL and its detail
    -- tables, without the extraction pipeline. Used by the Level 2 tests.
    --
    --   bill_code = 'FX_' || p_bill_code   (never collides with real uploads)
    --   status    = 'VALIDATED', l1_json = fixture.level1
    --   extract_json = a record_bill-shaped subset (customer_type,
    --     net_metering_indicators, percent_split, late_payment.not_to_be_paid,
    --     summary_lines, history_source, fpa_reference, source = 'FIXTURE')
    --   history rows: KE (family A) -> source 'bar-chart', else 'table';
    --     fixture.payments -> source 'payment-panel'
    --   KE "Net Metering Benefit" (from the fixture evidence) -> charge line
    --     with line_type 'other', include_in_l1 = 'N'
    -- Re-runnable: an existing FX_<code> bill is deleted first (cascade).
    -- Does not commit.
    ----------------------------------------------------------------------------

    c_prefix constant varchar2(3) := 'FX_';

    function load(p_bill_code in varchar2, p_fixture_json in clob) return number;

    -- bill_id of FX_<code>, or null
    function bill_id_of(p_bill_code in varchar2) return number;

    -- deletes every FX_ bill
    procedure delete_all;

end bd_fixture;
/
