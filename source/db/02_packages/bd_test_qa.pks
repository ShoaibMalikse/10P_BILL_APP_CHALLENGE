create or replace package bd_test_qa
authid definer
as
    ----------------------------------------------------------------------------
    -- BD_TEST_QA  --  tests for BD_ANALYTICS / BD_QA on the TRAINING fixtures
    -- (bills FX_<code>, loaded by source/tests/load_fixtures.sql).
    --
    -- Uses the BD_TEST assertion framework (counters, FAIL lines, summary).
    -- For every FX_ bill the key numbers are recomputed independently with
    -- plain SQL over BD_HISTORY / l1_json and compared with the builders'
    -- facts_json; KESC_0008 is also checked against the guide's golden
    -- answers (brief 1.2) and hand-checked values.
    --
    --   set serveroutput on size unlimited
    --   exec bd_test_qa.run_all        -- asserts + all 60 answers
    ----------------------------------------------------------------------------

    procedure run;              -- assertions only, prints the BD_TEST summary
    procedure print_answers;    -- 5 bills x 12 answers, plain text
    procedure print_markdown;   -- the same as markdown (source/tests/qa_training_answers.md)
    procedure run_all;          -- run + print_answers

end bd_test_qa;
/
