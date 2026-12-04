create or replace package bd_pipeline authid definer as
--------------------------------------------------------------------------------
-- BD_PIPELINE: end-to-end processing of ONE bill (orchestrator-owned contract).
-- Used by the APEX pages, the ORDS module and BD_BATCH. Error codes: BD-0065x.
--
-- Flow of process_bill:
--   preflight -> status EXTRACTING -> BD_LLM.call_vision(extract_system/extract_user,
--   record_bill.tool, EXTRACT_MODEL) -> BD_EXTRACTION row (pass 1) ->
--   BD_EXTRACT.persist_tool_input -> BD_VALIDATE.run -> if failed_fields not empty:
--   call_vision(verify, VERIFY_MODEL) -> BD_EXTRACTION (pass 2) -> BD_EXTRACT.merge_verify
--   -> BD_VALIDATE.run -> BD_L1.store -> status ANSWERING -> BD_QA.answer_all -> ANSWERED.
--   Any error: status ERROR, error_code (BD-xxxxx) + friendly error_message stored,
--   never a raw ORA- text for the user.
--------------------------------------------------------------------------------

    -- Create a BD_BILL row from an uploaded image. bill_code = file name without
    -- extension (e.g. KESC_0002); provider_hint from the prefix (KESC->KE, LESCO, IESCO).
    -- Rejects non png/jpeg MIME and empty/oversized images (BD-00651/BD-00652).
    -- p_image_proc / tiles: optional client-side processed image (EXIF-fixed, resized)
    -- and zoomed top/bottom crops; when null the original image is sent alone.
    function create_bill(
        p_file_name  in varchar2,
        p_mime_type  in varchar2,
        p_image      in blob,
        p_run_id     in number default null,
        p_image_proc in blob   default null,
        p_tile1      in blob   default null,
        p_tile2      in blob   default null
    ) return number;

    -- Run the whole flow above for one bill. Commits its own progress (status updates
    -- are visible to pollers). p_raise=false: errors are stored on the bill, not raised.
    procedure process_bill(
        p_bill_id in number,
        p_raise   in boolean default false
    );

    -- Re-run only the Level 2 answers (no LLM) for a bill that has an extraction.
    procedure reanswer(p_bill_id in number);

    -- {"bill_id":..,"bill_code":"..","status":"..","step":"..","error_code":..,
    --  "error_message":..,"flags":{..},"l1":{..}|null}
    function bill_status_json(p_bill_id in number) return clob;

    -- Free-form question about a bill (app chat + ORDS /ask).
    -- 1) CHAT_MODEL router -> {intent: Q1..Q12|TAX_SHARE|MONTHS_ABOVE|other}
    -- 2) canonical intent -> BD_QA builder (deterministic numbers)
    -- 3) other -> grounded CHAT_MODEL answer from facts JSON + BD_ANALYTICS outputs only.
    -- Persists a BD_ANSWER row (question_id null, intent set) and returns
    -- {"answer":..,"intent":..,"source":"CANONICAL|LLM","is_estimate":"Y|N",
    --  "method_note":..,"facts":{..}}
    function ask(
        p_bill_id  in number,
        p_question in varchar2
    ) return clob;

    -- Readiness for the UI banner: {"credential":"OK|MISSING|..","models":{..},"ok":true|false}
    function preflight_json return clob;

end bd_pipeline;
/
