create or replace package bd_parse
authid definer
as
    ----------------------------------------------------------------------------
    -- BD_PARSE  --  pure, deterministic parsers / formatters (no LLM, no tables)
    --
    -- Every function is NULL-safe and NEVER raises on bad input: unparseable
    -- text returns NULL (so "try_*" variants are not needed). Results do not
    -- depend on session NLS settings.
    ----------------------------------------------------------------------------

    -- Amount as printed -> number.
    --   'Rs. 19,964' -> 19964      'PKR 1,054.00' -> 1054     '0' -> 0
    --   '38209CR' / '38,209 CR'    -> -38209   (CR suffix = credit = negative)
    --   '-0.53' / '0.53-' / '(0.53)' -> -0.53
    --   '19,964/-' -> 19964 ('/-' suffix ignored)   'DR' suffix ignored
    --   any one negative marker makes the result negative (markers do not cancel)
    --   '', '-', 'N/A', '39411 / 2', '1.2.3' -> null
    function to_amount(p_text in varchar2) return number deterministic;

    -- Always-negative amount (subsidies, credits): -abs(to_amount(p_text)).
    function to_negative(p_text in varchar2) return number deterministic;

    -- Date as printed -> DATE (time 00:00), null if not a valid calendar date.
    --   '22nd Sep 2026', '24 AUG 26', '08-Sep-2026', '04-Sep-26', '27 SEP 26',
    --   '2026-09-22', '22/09/2026' (day first), '22.09.2026', '22/09/26',
    --   'Sep 22, 2026', 'September 22 2026'
    --   two-digit years mean 20yy.
    function to_date_any(p_text in varchar2) return date deterministic;

    -- Month label -> first day of that month.
    --   'Sep-26', 'SEP 26', 'APR 26', 'MAR 2026', 'Sep25', 'SEP25', 'AUG 25',
    --   'APR-25', 'Jul-26', 'July 2026', '2026-03', '2026/03', '03/2026',
    --   '09/26' (MM/YY, KE payment history)
    --   Falls back to trunc(to_date_any(p_text), 'MM') for a full date.
    function to_period(p_text in varchar2) return date deterministic;

    -- 'YYYY-MM' for a date (any day of the month); null for null.
    function period_to_text(p_date in date) return varchar2 deterministic;

    -- 'YYYY-MM-DD' for a date; null for null.
    function date_to_text(p_date in date) return varchar2 deterministic;

    -- Month name and year in English: 'July 2025'.
    function month_name(p_date in date) return varchar2 deterministic;

    -- Number with thousands separators.
    --   p_decimals null: integers without decimals ('3,430'), other values
    --                    with exactly 2 decimals ('3,430.24', '0.50')
    --   p_decimals n   : always n decimals (rounded half away from zero)
    function fmt_num(p_value in number, p_decimals in pls_integer default null)
        return varchar2 deterministic;

    -- PKR amount for answers: 'PKR ' || fmt_num(p_amount, p_decimals).
    --   Rule (p_decimals null): a whole number prints without decimals,
    --   anything else prints with exactly 2 decimals:
    --     3430.24 -> 'PKR 3,430.24'   3430 -> 'PKR 3,430'   20.5 -> 'PKR 20.50'
    --     -0.53   -> 'PKR -0.53'      null -> null
    --   Pass p_decimals => 2 to force '20.00' style when listing lines that
    --   are printed with decimals next to each other.
    function fmt_pkr(p_amount in number, p_decimals in pls_integer default null)
        return varchar2 deterministic;

    -- Month number 1..12 for a month word ('SEP', 'Sept', 'September'), else null.
    function month_no(p_word in varchar2) return pls_integer deterministic;

end bd_parse;
/
