create or replace package bd_batch authid definer as
--------------------------------------------------------------------------------
-- BD_BATCH: folder runs and the two submission CSVs (orchestrator-owned contract).
-- Error codes: BD-0060x.
--
-- A run = BD_RUN row + bills created with bd_pipeline.create_bill(p_run_id => run_id)
-- + a template set (DEFAULT = bundled test templates in BD_*_TEMPLATE, or RUN_<id>
-- for templates uploaded with the run). CSV row order and bill_id/question_id/question
-- text always come from the template, byte for byte.
--------------------------------------------------------------------------------

    function create_run(p_run_type in varchar2 default 'BATCH') return number;

    -- Load the two template CSVs (raw file text) for a run (template_set RUN_<id>) or,
    -- with p_run_id null, as the DEFAULT set. Parses RFC-4180; keeps question text exact.
    procedure load_templates(
        p_run_id     in number,
        p_level1_csv in clob,
        p_level2_csv in clob
    );

    -- Start processing all bills of the run. p_async=true: DBMS_SCHEDULER jobs
    -- (p_parallel at a time, each job creates/ends its own APEX session);
    -- p_async=false: process sequentially in this session (CLI/tests).
    procedure start_run(
        p_run_id   in number,
        p_parallel in pls_integer default 3,
        p_async    in boolean     default true
    );

    -- {"run_id":..,"status":"QUEUED|RUNNING|DONE|ERROR|CANCELLED","total":..,"done":..,
    --  "errors":..,"bills":[{"bill_id":..,"bill_code":..,"status":..,"error_message":..}]}
    function run_status_json(p_run_id in number) return clob;

    -- Build (and store in BD_RUN.level1_csv/level2_csv) the submission CSVs in template
    -- order. A bill in the template with no successful extraction still gets a row:
    -- level1 = all-null 18-key JSON; level2 = an explicit "could not read the bill" answer.
    -- No cell is ever empty.
    function level1_csv(p_run_id in number) return clob;
    function level2_csv(p_run_id in number) return clob;

    -- Validator for the generated CSVs (row counts, template order, byte-exact keys,
    -- JSON parses with 18 keys in order and numeric types, no empty cells, round-trip
    -- quoting). Returns {"ok":true|false,"checks":[{"name":..,"status":..,"detail":..}]}
    function validate_csv(p_run_id in number) return clob;

    procedure cancel_run(p_run_id in number);

end bd_batch;
/
