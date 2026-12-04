create or replace package bd_test_pipeline
authid definer
as
    ----------------------------------------------------------------------------
    -- BD_TEST_PIPELINE  --  offline tests for BD_CSV, BD_BATCH and BD_PIPELINE
    -- (uses the BD_TEST assert framework; no API key needed, no test-bill values).
    --
    --   set serveroutput on size unlimited
    --   exec bd_test_pipeline.run_all
    --
    -- test_csv          RFC-4180 reader/writer unit cases
    -- test_default_roundtrip
    --                   (a) DEFAULT templates + the FX_ training fixtures, whose
    --                   bill_code is TEMPORARILY remapped to 5 of the template's
    --                   codes inside an uncommitted run; both CSVs are built and
    --                   validated, then everything is ROLLED BACK (nothing stored)
    -- test_unprocessed_run
    --                   (b) a run with no processed bill: 10 / 120 rows, all-null
    --                   JSON, "could not read" answers, validate_csv ok
    -- test_errors       (c) create_bill rejects bad MIME / empty / non-image;
    --                   process_bill without the Web Credential -> ERROR BD-00201;
    --                   ask without a key (exact match + keyword fallback);
    --                   preflight_json; sync, async (DBMS_SCHEDULER) and cancel runs
    -- Needs: 07_default_templates.sql and source/tests/load_fixtures.sql loaded.
    ----------------------------------------------------------------------------
    procedure test_csv;
    procedure test_default_roundtrip;
    procedure test_unprocessed_run;
    procedure test_errors;
    procedure run_all;
end bd_test_pipeline;
/
