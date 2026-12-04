create or replace package body bd_test
as
    g_passed  pls_integer := 0;
    g_failed  pls_integer := 0;
    g_verbose boolean     := false;

    ----------------------------------------------------------------------------
    -- framework
    ----------------------------------------------------------------------------
    procedure reset is
    begin
        g_passed := 0;
        g_failed := 0;
    end reset;

    function passed_count return pls_integer is begin return g_passed; end passed_count;
    function failed_count return pls_integer is begin return g_failed; end failed_count;

    procedure set_verbose(p_verbose in boolean) is
    begin
        g_verbose := coalesce(p_verbose, false);
    end set_verbose;

    procedure suite(p_name in varchar2) is
    begin
        dbms_output.put_line('-- ' || p_name);
    end suite;

    procedure record_result(p_name in varchar2, p_ok in boolean, p_actual in varchar2, p_expected in varchar2) is
    begin
        if p_ok then
            g_passed := g_passed + 1;
            if g_verbose then
                dbms_output.put_line('pass ' || p_name);
            end if;
        else
            g_failed := g_failed + 1;
            dbms_output.put_line('FAIL ' || p_name
                                 || ' | expected: ' || coalesce(p_expected, '<null>')
                                 || ' | actual: '   || coalesce(p_actual, '<null>'));
        end if;
    end record_result;

    procedure assert_eq(p_name in varchar2, p_actual in number, p_expected in number) is
    begin
        record_result(p_name,
                      (p_actual is null and p_expected is null) or p_actual = p_expected,
                      to_char(p_actual, 'TM9', 'NLS_NUMERIC_CHARACTERS=''.,'''),
                      to_char(p_expected, 'TM9', 'NLS_NUMERIC_CHARACTERS=''.,'''));
    end assert_eq;

    procedure assert_eq(p_name in varchar2, p_actual in varchar2, p_expected in varchar2) is
    begin
        record_result(p_name,
                      (p_actual is null and p_expected is null) or p_actual = p_expected,
                      '"' || p_actual || '"', '"' || p_expected || '"');
    end assert_eq;

    procedure assert_eq(p_name in varchar2, p_actual in date, p_expected in date) is
    begin
        record_result(p_name,
                      (p_actual is null and p_expected is null) or p_actual = p_expected,
                      to_char(p_actual, 'YYYY-MM-DD HH24:MI:SS'),
                      to_char(p_expected, 'YYYY-MM-DD HH24:MI:SS'));
    end assert_eq;

    procedure assert_true(p_name in varchar2, p_condition in boolean) is
    begin
        record_result(p_name, coalesce(p_condition, false),
                      case when p_condition then 'true' when not p_condition then 'false' end, 'true');
    end assert_true;

    procedure assert_null(p_name in varchar2, p_actual in varchar2) is
    begin
        record_result(p_name, p_actual is null, '"' || p_actual || '"', null);
    end assert_null;

    procedure summary is
    begin
        dbms_output.put_line('BD_TEST SUMMARY: ' || g_passed || ' passed, ' || g_failed
                             || ' failed (' || (g_passed + g_failed) || ' cases)'
                             || case when g_failed = 0 then ' - ALL GREEN' end);
    end summary;

    ----------------------------------------------------------------------------
    -- suite: BD_PARSE
    -- Values are generic or from the golden training bill KESC_0008 (brief §1.2).
    ----------------------------------------------------------------------------
    procedure test_parse is
    begin
        suite('test_parse: to_amount');
        assert_eq('amount Rs. 19,964',          bd_parse.to_amount('Rs. 19,964'),     19964);
        assert_eq('amount Rs.19,964/-',         bd_parse.to_amount('Rs.19,964/-'),    19964);
        assert_eq('amount PKR 3,430.24',        bd_parse.to_amount('PKR 3,430.24'),   3430.24);
        assert_eq('amount 1,054.00',            bd_parse.to_amount('1,054.00'),       1054);
        assert_eq('amount 663.51',              bd_parse.to_amount('663.51'),         663.51);
        assert_eq('amount 38209CR',             bd_parse.to_amount('38209CR'),        -38209);
        assert_eq('amount 54,770 CR',           bd_parse.to_amount('54,770 CR'),      -54770);
        assert_eq('amount 54770cr lower',       bd_parse.to_amount('54770cr'),        -54770);
        assert_eq('amount leading minus',       bd_parse.to_amount('-0.53'),          -0.53);
        assert_eq('amount trailing minus',      bd_parse.to_amount('0.53-'),          -0.53);
        assert_eq('amount trailing minus comma',bd_parse.to_amount('1,393-'),         -1393);
        assert_eq('amount parentheses',         bd_parse.to_amount('(1,393.50)'),     -1393.5);
        assert_eq('amount Rs. -0.41',           bd_parse.to_amount('Rs. -0.41'),      -0.41);
        assert_eq('amount minus and CR',        bd_parse.to_amount('-500CR'),         -500);
        assert_eq('amount zero',                bd_parse.to_amount('0'),              0);
        assert_eq('amount 0.00',                bd_parse.to_amount('0.00'),           0);
        assert_eq('amount Rs. 0',               bd_parse.to_amount('Rs. 0'),          0);
        assert_eq('amount spaces',              bd_parse.to_amount('  2,860.62  '),   2860.62);
        assert_eq('amount plus sign',           bd_parse.to_amount('+52.91'),         52.91);
        assert_eq('amount .5',                  bd_parse.to_amount('.5'),             0.5);
        assert_eq('amount unicode minus',       bd_parse.to_amount(unistr('\2212') || '64.93'), -64.93);
        assert_eq('amount DR suffix',           bd_parse.to_amount('120DR'),          120);
        assert_eq('amount large',               bd_parse.to_amount('1,234,567.89'),   1234567.89);
        assert_eq('amount null',                bd_parse.to_amount(null),             to_number(null));
        assert_eq('amount blank',               bd_parse.to_amount('   '),            to_number(null));
        assert_eq('amount dash only',           bd_parse.to_amount('-'),              to_number(null));
        assert_eq('amount N/A',                 bd_parse.to_amount('N/A'),            to_number(null));
        assert_eq('amount 39411 / 2',           bd_parse.to_amount('39411 / 2'),      to_number(null));
        assert_eq('amount 1.2.3',               bd_parse.to_amount('1.2.3'),          to_number(null));
        assert_eq('amount Rs. only',            bd_parse.to_amount('Rs.'),            to_number(null));
        assert_eq('to_negative subsidy',        bd_parse.to_negative('1,393'),        -1393);
        assert_eq('to_negative already neg',    bd_parse.to_negative('1393CR'),       -1393);
        assert_eq('to_negative null',           bd_parse.to_negative(''),             to_number(null));

        suite('test_parse: to_date_any');
        assert_eq('date 22nd Sep 2026',         bd_parse.to_date_any('22nd Sep 2026'),  date '2026-09-22');
        assert_eq('date 1st Oct 2026',          bd_parse.to_date_any('1st Oct 2026'),   date '2026-10-01');
        assert_eq('date 3rd May 2026',          bd_parse.to_date_any('3rd May 2026'),   date '2026-05-03');
        assert_eq('date 24 AUG 26',             bd_parse.to_date_any('24 AUG 26'),      date '2026-08-24');
        assert_eq('date 08-Sep-2026',           bd_parse.to_date_any('08-Sep-2026'),    date '2026-09-08');
        assert_eq('date 04-Sep-26',             bd_parse.to_date_any('04-Sep-26'),      date '2026-09-04');
        assert_eq('date 27 SEP 26',             bd_parse.to_date_any('27 SEP 26'),      date '2026-09-27');
        assert_eq('date 2026-09-22',            bd_parse.to_date_any('2026-09-22'),     date '2026-09-22');
        assert_eq('date 22/09/2026',            bd_parse.to_date_any('22/09/2026'),     date '2026-09-22');
        assert_eq('date 22.09.2026',            bd_parse.to_date_any('22.09.2026'),     date '2026-09-22');
        assert_eq('date 07/04/26',              bd_parse.to_date_any('07/04/26'),       date '2026-04-07');
        assert_eq('date 03-Apr-26 (KESC_0008)', bd_parse.to_date_any('03-Apr-26'),      date '2026-04-03');
        assert_eq('date 21st Apr 2026',         bd_parse.to_date_any('21st Apr 2026'),  date '2026-04-21');
        assert_eq('date Sep 22, 2026',          bd_parse.to_date_any('Sep 22, 2026'),   date '2026-09-22');
        assert_eq('date September 22 2026',     bd_parse.to_date_any('September 22 2026'), date '2026-09-22');
        assert_eq('date lower case',            bd_parse.to_date_any('24 aug 26'),      date '2026-08-24');
        assert_eq('date 29 Feb 2028 leap',      bd_parse.to_date_any('29 Feb 2028'),    date '2028-02-29');
        assert_eq('date 31 Feb 2026 invalid',   bd_parse.to_date_any('31 Feb 2026'),    to_date(null));
        assert_eq('date 13/13/2026 invalid',    bd_parse.to_date_any('13/13/2026'),     to_date(null));
        assert_eq('date Till 01--CT garbled',   bd_parse.to_date_any('Till 01--CT'),    to_date(null));
        assert_eq('date month only',            bd_parse.to_date_any('Sep-26'),         to_date(null));
        assert_eq('date null',                  bd_parse.to_date_any(null),             to_date(null));
        assert_eq('date garbage',               bd_parse.to_date_any('abc'),            to_date(null));

        suite('test_parse: to_period');
        assert_eq('period Sep-26',              bd_parse.to_period('Sep-26'),     date '2026-09-01');
        assert_eq('period SEP 26',              bd_parse.to_period('SEP 26'),     date '2026-09-01');
        assert_eq('period APR 26',              bd_parse.to_period('APR 26'),     date '2026-04-01');
        assert_eq('period MAR 2026',            bd_parse.to_period('MAR 2026'),   date '2026-03-01');
        assert_eq('period Sep25',               bd_parse.to_period('Sep25'),      date '2025-09-01');
        assert_eq('period SEP25',               bd_parse.to_period('SEP25'),      date '2025-09-01');
        assert_eq('period AUG 25',              bd_parse.to_period('AUG 25'),     date '2025-08-01');
        assert_eq('period APR-25',              bd_parse.to_period('APR-25'),     date '2025-04-01');
        assert_eq('period Jul-26',              bd_parse.to_period('Jul-26'),     date '2026-07-01');
        assert_eq('period 2026-03',             bd_parse.to_period('2026-03'),    date '2026-03-01');
        assert_eq('period FEB-26',              bd_parse.to_period('FEB-26'),     date '2026-02-01');
        assert_eq('period July 2025',           bd_parse.to_period('July 2025'),  date '2025-07-01');
        assert_eq('period 03/2026',             bd_parse.to_period('03/2026'),    date '2026-03-01');
        assert_eq('period 09/26 (MM/YY)',       bd_parse.to_period('09/26'),      date '2026-09-01');
        assert_eq('period full date',           bd_parse.to_period('22nd Sep 2026'), date '2026-09-01');
        assert_eq('period DEC-25 year end',     bd_parse.to_period('DEC-25'),     date '2025-12-01');
        assert_eq('period 2026-13 invalid',     bd_parse.to_period('2026-13'),    to_date(null));
        assert_eq('period XYZ 26 invalid',      bd_parse.to_period('XYZ 26'),     to_date(null));
        assert_eq('period null',                bd_parse.to_period(null),         to_date(null));

        suite('test_parse: formatting');
        assert_eq('period_to_text',             bd_parse.period_to_text(date '2026-04-01'), '2026-04');
        assert_eq('period_to_text mid-month',   bd_parse.period_to_text(date '2026-04-17'), '2026-04');
        assert_eq('period_to_text null',        bd_parse.period_to_text(null),               to_char(null));
        assert_eq('date_to_text',               bd_parse.date_to_text(date '2026-04-21'),   '2026-04-21');
        assert_eq('fmt_pkr decimals',           bd_parse.fmt_pkr(3430.24),  'PKR 3,430.24');
        assert_eq('fmt_pkr integer',            bd_parse.fmt_pkr(3430),     'PKR 3,430');
        assert_eq('fmt_pkr 1054.00 as number',  bd_parse.fmt_pkr(1054.00),  'PKR 1,054');
        assert_eq('fmt_pkr one decimal',        bd_parse.fmt_pkr(20.5),     'PKR 20.50');
        assert_eq('fmt_pkr forced 2',           bd_parse.fmt_pkr(20, 2),    'PKR 20.00');
        assert_eq('fmt_pkr forced 0',           bd_parse.fmt_pkr(3716.4, 0),'PKR 3,716');
        assert_eq('fmt_pkr negative',           bd_parse.fmt_pkr(-0.53),    'PKR -0.53');
        assert_eq('fmt_pkr zero',               bd_parse.fmt_pkr(0),        'PKR 0');
        assert_eq('fmt_pkr small',              bd_parse.fmt_pkr(0.5),      'PKR 0.50');
        assert_eq('fmt_pkr million',            bd_parse.fmt_pkr(1234567.891), 'PKR 1,234,567.89');
        assert_eq('fmt_pkr null',               bd_parse.fmt_pkr(null),     to_char(null));
        assert_eq('fmt_num units',              bd_parse.fmt_num(1203),     '1,203');
        assert_eq('fmt_num 1 decimal',          bd_parse.fmt_num(16.6123, 1), '16.6');
        assert_eq('month_name July 2025',       bd_parse.month_name(date '2025-07-01'), 'July 2025');
        assert_eq('month_name mid-month',       bd_parse.month_name(date '2025-08-15'), 'August 2025');
        assert_eq('month_name null',            bd_parse.month_name(null),  to_char(null));
        assert_eq('month_no Sept',              bd_parse.month_no('Sept'),  9);
        assert_eq('month_no September',         bd_parse.month_no('SEPTEMBER'), 9);
        assert_eq('month_no too short',         bd_parse.month_no('SE'),    to_number(null));

        suite('test_parse: golden bill KESC_0008 round trip');
        assert_eq('golden bill_month',  bd_parse.period_to_text(bd_parse.to_period('Apr-26')), '2026-04');
        assert_eq('golden arrears',     bd_parse.to_amount('-0.53'),    -0.53);
        assert_eq('golden total_taxes', bd_parse.to_amount('569.62'),   569.62);
        assert_eq('golden tax share',   bd_parse.fmt_num(round(569.62 / 3430.24 * 100, 1), 1), '16.6');
    end test_parse;

    ----------------------------------------------------------------------------
    -- suite: BD_CORE
    ----------------------------------------------------------------------------
    procedure delete_log(p_log_id in number) is
        pragma autonomous_transaction;
    begin
        delete from bd_llm_log where log_id = p_log_id;
        commit;
    end delete_log;

    procedure test_core is
        l_msg   varchar2(4000);
        l_id    number;
        l_purp  bd_llm_log.purpose%type;
        l_hash  bd_llm_log.prompt_hash%type;
    begin
        suite('test_core');
        assert_eq('bd_code numeric',    bd_core.bd_code('101'),      'BD-00101');
        assert_eq('bd_code full',       bd_core.bd_code('BD-00205'), 'BD-00205');
        assert_eq('code_from_error',    bd_core.code_from_error('ORA-20000: BD-00301: Image unreadable'), 'BD-00301');
        assert_eq('get_config missing default', bd_core.get_config('BD_TEST_NO_SUCH_KEY', 'dflt'), 'dflt');
        assert_eq('get_config APP_ID',  bd_core.get_config_num('APP_ID'), 102);
        assert_eq('get_config case-insensitive', bd_core.get_config('anthropic_version'), '2023-06-01');

        begin
            bd_core.raise_bd('101', 'Test message');
            l_msg := 'no error';
        exception
            when others then
                l_msg := sqlerrm;
                assert_eq('raise_bd sqlcode', sqlcode, -20000);
        end;
        assert_eq('raise_bd message', l_msg, 'ORA-20000: BD-00101: Test message');

        begin
            l_msg := bd_core.get_config_req('BD_TEST_NO_SUCH_KEY');
        exception
            when others then
                l_msg := bd_core.code_from_error(sqlerrm);
        end;
        assert_eq('get_config_req missing raises BD-00101', l_msg, 'BD-00101');

        l_id := bd_core.log_llm(p_purpose => 'test', p_model => 'unit-test',
                                p_prompt_text => 'hello', p_request_json => 'not json',
                                p_response_json => '{"ok":true}');
        select purpose, prompt_hash into l_purp, l_hash from bd_llm_log where log_id = l_id;
        assert_true('log_llm returns id', l_id is not null);
        assert_eq('log_llm purpose upper-cased', l_purp, 'TEST');
        assert_eq('log_llm sha256 of prompt',
                  l_hash, '2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824');
        delete_log(l_id);
    end test_core;

    ----------------------------------------------------------------------------
    procedure run_all is
    begin
        reset;
        dbms_output.put_line('BD_TEST run_all ' || to_char(systimestamp, 'YYYY-MM-DD HH24:MI:SS'));
        test_parse;
        test_core;
        summary;
    end run_all;

end bd_test;
/
