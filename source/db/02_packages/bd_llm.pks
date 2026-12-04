create or replace package bd_llm
authid definer
as
    ----------------------------------------------------------------------------
    -- BD_LLM  --  LLM gateway over raw REST (APEX_WEB_SERVICE.MAKE_REST_REQUEST
    --             + Web Credential). MODEL_PROVIDER selects the API:
    --   anthropic: Messages API (credential WEB_CREDENTIAL, header x-api-key)
    --   gemini:    generateContent (credential GEMINI_WEB_CREDENTIAL, header
    --              x-goog-api-key). Requests/responses are translated to and
    --              from the Anthropic shape inside http_call, so callers are
    --              provider-neutral. Busy/quota/timeout on a Gemini model switches
    --              once to GEMINI_FALLBACK_MODEL.
    --
    -- Settings (BD_CONFIG via bd_core.get_config):
    --   MODEL_PROVIDER, ANTHROPIC_URL, ANTHROPIC_VERSION, HTTP_TIMEOUT_S,
    --   WEB_CREDENTIAL, GEMINI_URL, GEMINI_WEB_CREDENTIAL, GEMINI_FALLBACK_MODEL,
    --   GEMINI_MEDIA_RESOLUTION, GEMINI_THINKING_HEADROOM, APP_ID, CHAT_MODEL (ping).
    -- The API key lives only in the Web Credential.
    -- It is never read, returned or logged here.
    --
    -- Claude API rules (CLAUDE.md): no forced tool_choice (always {"type":"auto"}),
    -- no temperature/top_p/top_k, no assistant prefill, adaptive thinking
    -- (depth via output_config.effort), stop_reason checked before content.
    --
    -- Every HTTP attempt (and every pre-flight failure) writes one BD_LLM_LOG
    -- row via bd_core.log_llm, with base64 image data replaced by
    -- "<image N bytes>". stop_reason is in BD_LLM_LOG.stop_reason and
    -- response_json; for refusal /
    -- max_tokens it is also in error_message.
    --
    -- APEX session: Web Credentials need an APEX session. call_* run
    -- ensure_apex_session automatically when none exists (SQLcl, jobs, ORDS);
    -- the session is kept for later calls. Call end_apex_session when done.
    --
    -- Errors (bd_core.raise_bd, ORA-20000 'BD-002nn: <text>'):
    ----------------------------------------------------------------------------
    c_err_auth        constant varchar2(8) := 'BD-00201'; -- 401 / credential missing or empty
    c_err_bad_request constant varchar2(8) := 'BD-00202'; -- 400 (API message included)
    c_err_too_large   constant varchar2(8) := 'BD-00203'; -- 413 image/request too large
    c_err_overloaded  constant varchar2(8) := 'BD-00204'; -- 429/529/5xx after retries
    c_err_timeout     constant varchar2(8) := 'BD-00205'; -- transfer timeout after one retry
    c_err_refusal     constant varchar2(8) := 'BD-00206'; -- stop_reason = refusal
    c_err_truncated   constant varchar2(8) := 'BD-00207'; -- stop_reason = max_tokens
    c_err_no_tool     constant varchar2(8) := 'BD-00208'; -- no tool_use block after retry
    c_err_http        constant varchar2(8) := 'BD-00209'; -- other HTTP status / transport error
    c_err_session     constant varchar2(8) := 'BD-00210'; -- APEX session could not be created
    c_err_input       constant varchar2(8) := 'BD-00211'; -- invalid arguments (no images, bad JSON)

    ----------------------------------------------------------------------------
    -- Types
    ----------------------------------------------------------------------------
    type t_image is record (
        content   blob,
        mime_type varchar2(100)      -- image/jpeg | image/png | image/webp | image/gif
    );
    type t_images is table of t_image index by pls_integer;   -- dense, 1..n

    -- details of the last HTTP attempt (for BD_EXTRACTION etc.)
    type t_call_info is record (
        log_id        number,
        http_status   number,
        stop_reason   varchar2(50),
        input_tokens  number,
        output_tokens number,
        latency_ms    number,
        attempts      pls_integer,
        request_id    varchar2(200),
        request_json  clob,          -- stripped of base64 image data
        response_json clob           -- full response body
    );

    ----------------------------------------------------------------------------
    -- APEX session
    ----------------------------------------------------------------------------
    -- Creates an APEX session (user BD_BATCH) when apex_application.g_flow_id
    -- is null. No-op inside an existing APEX session. Raises BD-00210.
    procedure ensure_apex_session(
        p_app_id   in number   default null,      -- null = BD_CONFIG APP_ID
        p_username in varchar2 default 'BD_BATCH'
    );
    -- Deletes the session only if ensure_apex_session created it.
    procedure end_apex_session;

    ----------------------------------------------------------------------------
    -- Calls
    ----------------------------------------------------------------------------
    -- Raw Messages API call. Returns the full response JSON.
    -- p_messages: JSON array of messages. p_tools: one tool object or an array
    -- (tool_choice auto is added). p_strict adds "strict": true to each tool.
    -- p_effort: low | medium | high | max (output_config.effort), null = default.
    -- Raises BD-00206 on refusal, BD-00207 on max_tokens.
    function call_messages(
        p_purpose        in varchar2,
        p_model          in varchar2,
        p_system         in clob,
        p_messages       in clob,
        p_tools          in clob     default null,
        p_max_tokens     in number   default 4096,
        p_effort         in varchar2 default null,
        p_bill_id        in number   default null,
        p_run_id         in number   default null,
        p_prompt_name    in varchar2 default null,
        p_prompt_version in number   default null,
        p_strict         in boolean  default false
    ) return clob;

    function call_messages(
        p_purpose        in varchar2,
        p_model          in varchar2,
        p_system         in clob,
        p_messages       in json_array_t,
        p_tools          in clob     default null,
        p_max_tokens     in number   default 4096,
        p_effort         in varchar2 default null,
        p_bill_id        in number   default null,
        p_run_id         in number   default null,
        p_prompt_name    in varchar2 default null,
        p_prompt_version in number   default null,
        p_strict         in boolean  default false
    ) return clob;

    -- Vision + tool call. Image blocks (in p_images order) precede the text
    -- block. p_tool_json = one tool definition (name, description,
    -- input_schema); sent with "strict": true and tool_choice auto. If the
    -- reply has no tool_use block, retries once with an extra instruction.
    -- Returns tool_use.input (JSON object) of the first tool_use block.
    function call_vision(
        p_purpose        in varchar2,
        p_model          in varchar2,
        p_system         in clob,
        p_user_text      in clob,
        p_images         in t_images,
        p_tool_json      in clob,
        p_max_tokens     in number   default 16000,
        p_effort         in varchar2 default null,
        p_bill_id        in number   default null,
        p_run_id         in number   default null,
        p_prompt_name    in varchar2 default null,
        p_prompt_version in number   default null
    ) return clob;

    -- Single user turn, no tools. Returns the concatenated text blocks
    -- (thinking blocks skipped).
    function call_text(
        p_purpose        in varchar2,
        p_model          in varchar2,
        p_system         in clob,
        p_user_text      in clob,
        p_max_tokens     in number   default 2048,
        p_effort         in varchar2 default null,
        p_bill_id        in number   default null,
        p_run_id         in number   default null,
        p_prompt_name    in varchar2 default null,
        p_prompt_version in number   default null
    ) return clob;

    -- Details of the last HTTP attempt in this DB session.
    function last_call return t_call_info;

    ----------------------------------------------------------------------------
    -- Pre-flight
    ----------------------------------------------------------------------------
    -- 'OK: ...' | 'MISSING: ...' | 'NO_SECRET: ...' | 'UNKNOWN: ...'
    -- Checks the Web Credential exists (and has a secret, if visible). No API call.
    function preflight return varchar2;
    -- Minimal API call (CHAT_MODEL, max_tokens 16). 'OK: ...' or 'ERROR: BD-...'.
    function ping return varchar2;

    -- Provider switch (commits). Sets MODEL_PROVIDER and copies
    -- <PROVIDER>_EXTRACT_MODEL / _VERIFY_MODEL / _CHAT_MODEL into the active
    -- EXTRACT_MODEL / VERIFY_MODEL / CHAT_MODEL keys. 'anthropic' | 'gemini'.
    procedure set_provider(p_provider in varchar2);
    function current_provider return varchar2;

    -- Gemini adapter (public for offline unit tests): Anthropic-shaped request
    -- -> generateContent body; generateContent response -> Anthropic-shaped
    -- response (content[] with tool_use/text, stop_reason, usage).
    function gemini_request(p_request in clob) return clob;
    function gemini_response(p_resp in clob) return clob;

    ----------------------------------------------------------------------------
    -- Builders (public for offline unit tests in BD_TEST_LLM)
    ----------------------------------------------------------------------------
    function build_request(
        p_model      in varchar2,
        p_system     in clob,
        p_messages   in clob,
        p_tools      in clob     default null,
        p_max_tokens in number   default 4096,
        p_effort     in varchar2 default null,
        p_strict     in boolean  default false
    ) return clob;

    -- [{"role":"user","content":[image..., text, (extra text)]}]
    function build_vision_messages(
        p_user_text  in clob,
        p_images     in t_images,
        p_extra_text in varchar2 default null
    ) return clob;

    -- Replaces every base64 image "data" with "<image N bytes>".
    function strip_images(p_request_json in clob) return clob;

    -- base64 of a BLOB, no line breaks, padded.
    function to_base64(p_blob in blob) return clob;

    -- 'BD-002nn: friendly text' for an HTTP status + response body.
    function error_for_status(p_status in number, p_body in clob) return varchar2;

end bd_llm;
/
