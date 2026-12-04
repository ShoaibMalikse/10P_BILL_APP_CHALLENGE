create or replace package bd_test
authid definer
as
    ----------------------------------------------------------------------------
    -- BD_TEST  --  tiny unit-test framework + test suites
    --
    -- Usage (SQLcl):
    --   set serveroutput on size unlimited
    --   exec bd_test.run_all
    --
    -- Each assert_* counts one case. Failures print 'FAIL <name> ...' through
    -- dbms_output; passes are silent unless verbose is on. NULL equals NULL.
    -- Suites are procedures named test_<area>; run_all calls them all and
    -- prints 'BD_TEST SUMMARY: <n> passed, <m> failed (<total> cases)'.
    -- Other workers add their suites here (test_l1, test_analytics, ...) and
    -- register them in run_all.
    ----------------------------------------------------------------------------

    -- counters
    procedure reset;
    function passed_count return pls_integer;
    function failed_count return pls_integer;
    procedure set_verbose(p_verbose in boolean);

    -- section header in the output
    procedure suite(p_name in varchar2);

    -- assertions
    procedure assert_eq(p_name in varchar2, p_actual in number,   p_expected in number);
    procedure assert_eq(p_name in varchar2, p_actual in varchar2, p_expected in varchar2);
    procedure assert_eq(p_name in varchar2, p_actual in date,     p_expected in date);
    procedure assert_true(p_name in varchar2, p_condition in boolean);
    procedure assert_null(p_name in varchar2, p_actual in varchar2);

    -- prints the summary line and returns nothing; see failed_count
    procedure summary;

    -- suites
    procedure test_parse;
    procedure test_core;

    -- reset, run every suite, print the summary
    procedure run_all;

end bd_test;
/
