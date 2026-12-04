create or replace package bd_core
authid definer
as
    ----------------------------------------------------------------------------
    -- BD_CORE  --  shared helpers for the Utility Bill Decoder
    --   * config access (BD_CONFIG)
    --   * application errors (BD-xxxxx codes)
    --   * LLM call logging (BD_LLM_LOG, autonomous transaction)
    --
    -- Error codes: raise_bd raises ORA-20000 with the message
    --   'BD-nnnnn: <text>'. The APEX error handler maps BD- codes to friendly
    --   messages. Ranges (one per package, so workers never collide):
    --     BD-001xx  BD_CORE / config       BD-005xx  BD_QA / BD_ANALYTICS
    --     BD-002xx  BD_LLM (API, HTTP)     BD-006xx  BD_BATCH / BD_CSV
    --     BD-003xx  BD_EXTRACT             BD-007xx  ORDS / REST
    --     BD-004xx  BD_VALIDATE / BD_L1    BD-009xx  install / admin
    ----------------------------------------------------------------------------

    c_app_error      constant pls_integer := -20000;

    -- codes owned by BD_CORE
    c_err_config_missing constant varchar2(8) := 'BD-00101';  -- required config key missing or empty
    c_err_config_secret  constant varchar2(8) := 'BD-00102';  -- attempt to store a value in a secret key
    c_err_config_number  constant varchar2(8) := 'BD-00103';  -- config value is not a number

    ----------------------------------------------------------------------------
    -- Config
    ----------------------------------------------------------------------------
    -- Value of p_key (case-insensitive). Returns p_default when the key is
    -- missing or its value is null. Never raises.
    function get_config(
        p_key     in varchar2,
        p_default in varchar2 default null
    ) return varchar2;

    -- Like get_config, but raises BD-00101 when the value is missing/empty.
    function get_config_req(p_key in varchar2) return varchar2;

    -- Numeric value; p_default when missing; raises BD-00103 when not numeric.
    function get_config_num(
        p_key     in varchar2,
        p_default in number default null
    ) return number;

    -- Insert or update a key (key is upper-cased). Raises BD-00102 for a key
    -- marked is_secret = 'Y'. p_description null keeps the current description.
    -- Does not commit.
    procedure set_config(
        p_key         in varchar2,
        p_value       in varchar2,
        p_description in varchar2 default null
    );

    ----------------------------------------------------------------------------
    -- Errors
    ----------------------------------------------------------------------------
    -- Raises ORA-20000 'BD-nnnnn: <p_msg>'. p_code may be 'BD-00101', '00101'
    -- or '101' (numeric parts are left-padded to 5 digits).
    procedure raise_bd(p_code in varchar2, p_msg in varchar2);

    -- Normalised 'BD-nnnnn' code.
    function bd_code(p_code in varchar2) return varchar2;

    -- Extracts 'BD-nnnnn' from an error message (e.g. sqlerrm), or null.
    function code_from_error(p_message in varchar2) return varchar2;

    ----------------------------------------------------------------------------
    -- LLM log (autonomous transaction: the row survives a caller rollback)
    ----------------------------------------------------------------------------
    -- Inserts one BD_LLM_LOG row and returns log_id. prompt_hash defaults to
    -- SHA-256 (hex) of p_prompt_text. JSON arguments that do not parse are
    -- stored as null (the raw body still goes in p_response_text).
    -- p_purpose: EXTRACT | VERIFY | ROUTE | ANSWER | POLISH | EXPLAIN | CHAT | TEST | OTHER
    -- p_stop_reason: the API stop_reason of the attempt (BD_LLM_LOG.stop_reason).
    function log_llm(
        p_purpose        in varchar2,
        p_model          in varchar2 default null,
        p_bill_id        in number   default null,
        p_run_id         in number   default null,
        p_prompt_name    in varchar2 default null,
        p_prompt_version in number   default null,
        p_prompt_text    in clob     default null,
        p_request_json   in clob     default null,
        p_response_text  in clob     default null,
        p_response_json  in clob     default null,
        p_input_tokens   in number   default null,
        p_output_tokens  in number   default null,
        p_latency_ms     in number   default null,
        p_http_status    in number   default null,
        p_error_code     in varchar2 default null,
        p_error_message  in varchar2 default null,
        p_prompt_hash    in varchar2 default null,
        p_stop_reason    in varchar2 default null
    ) return number;

    -- SHA-256 hex of a CLOB (null for null).
    function sha256(p_text in clob) return varchar2;

    -- Current user: APEX APP_USER, else the DB session user.
    function current_user_name return varchar2;

end bd_core;
/
