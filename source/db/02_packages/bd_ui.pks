create or replace package bd_ui authid definer as
--------------------------------------------------------------------------------
-- BD_UI: server side of the APEX app (app 102). Owned by the bd-apex-ui worker.
--
--   * error handling : apex_error_handler (application error handling function)
--                      maps BD-xxxxx errors to friendly text, hides ORA- details
--   * AJAX callbacks : ajax_* procedures, called from page processes (point
--                      ajaxCallback); each writes ONE JSON object with
--                      "ok":true|false and never raises
--   * HTML renderers : *_html functions used by Dynamic Content regions. Every
--                      value is escaped. CSS classes are bd-* (bd-app.css);
--                      behaviour lives in bd-app.js / bd-upload.js (data-bd-*)
--
-- Uses the contracts BD_PIPELINE, BD_BATCH, BD_LLM, BD_CORE (specs only).
--------------------------------------------------------------------------------

    c_upload_collection constant varchar2(30) := 'BD_UPLOAD';

    -- Errors ------------------------------------------------------------------
    function error_code_of(p_message in varchar2) return varchar2;
    -- BD-xxxxx messages keep their own (user-written) text; anything else
    -- (ORA-, PLS-) becomes a generic message without details.
    function friendly_error(p_message in varchar2) return varchar2;
    function apex_error_handler(p_error in apex_error.t_error)
        return apex_error.t_error_result;

    -- URLs --------------------------------------------------------------------
    function bill_url(p_bill_id in number) return varchar2;
    function ask_url(p_bill_id in number) return varchar2;

    -- AJAX callbacks (apex.server.process). Inputs: g_x01.., g_f01/g_f02 chunks.
    -- x01 = ORIG|PROC|TILE1|TILE2, x02 = 'RESET' clears the staging collection,
    -- f01 = base64 chunks of the image
    procedure ajax_upload_part;
    -- x01 file name, x02 MIME, x03 run id (batch) or null, x04 'Y' = process now
    -- (one-off DBMS_SCHEDULER job) -> {ok,bill_id,bill_code,detail_url}
    procedure ajax_create_bill;
    -- x01 bill id -> {ok, detail_url, bill:<bill_status_json>}
    procedure ajax_bill_status;
    -- x01 bill id -> {ok, src:<data URI>}
    procedure ajax_image;
    -- x01 bill id, x02 question -> {ok, result:<bd_pipeline.ask>}
    procedure ajax_ask;
    -- f01/f02 optional template CSV text chunks -> {ok, run_id}
    procedure ajax_run_create;
    -- x01 run id
    procedure ajax_run_start;
    procedure ajax_run_status;
    -- x01 run id -> builds both CSVs, then {ok, validation:<validate_csv>}
    procedure ajax_run_validate;
    -- x01 = 1|2, x02 run id -> {ok, filename, csv}
    procedure ajax_csv;
    -- -> {ok, preflight, ping}
    procedure ajax_ping;
    -- x01 = gemini|anthropic
    procedure ajax_set_provider;
    -- deletes every bill with status ERROR (child rows cascade; LLM log rows keep, unlinked) -> {ok, deleted}
    procedure ajax_delete_failed;

    -- HTML renderers (Dynamic Content regions) --------------------------------
    function preflight_banner_html return clob;
    function recent_bills_html(p_limit in number default 12) return clob;
    function bill_detail_html(p_bill_id in number) return clob;
    function ask_html(p_bill_id in number) return clob;
    function admin_html return clob;

end bd_ui;
/
