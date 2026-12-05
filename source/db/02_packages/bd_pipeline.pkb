create or replace package body bd_pipeline
as
    ----------------------------------------------------------------------------
    -- Error codes (BD-0065x)
    --   BD-00650 unexpected error in a pipeline step (details: APEX debug log)
    --   BD-00651 not a PNG or JPEG image
    --   BD-00652 empty, missing or oversized upload
    --   BD-00653 image too large to send to the model (> 5 MB)
    --   BD-00654 bill not found
    --   BD-00655 prompt not installed (BD_PROMPT)
    --   BD-00656 bill not read yet (ask / reanswer)
    --   BD-00657 empty question
    --   BD-00658 file name missing
    --   BD-00659 the model returned an empty answer
    --
    -- Config keys read (BD_CONFIG, all optional except the models):
    --   EXTRACT_MODEL, VERIFY_MODEL, CHAT_MODEL, MAX_TOKENS_EXTRACT (16000),
    --   EXTRACT_EFFORT, VERIFY_EFFORT, ROUTER_EFFORT (low), ANSWER_EFFORT,
    --   VERIFY_ENABLED (Y), MAX_UPLOAD_MB (20)
    ----------------------------------------------------------------------------
    c_model_max_bytes constant number := 5 * 1024 * 1024;   -- Anthropic: ~5 MB per image

    type t_prompt is record (
        name    varchar2(100),
        version number,
        body    clob
    );

    g_ping      varchar2(4000);
    g_ping_at   date;

    ----------------------------------------------------------------------------
    -- small helpers
    ----------------------------------------------------------------------------
    function is_json(p_text in clob) return boolean
    is
        l_ok number;
    begin
        if p_text is null or dbms_lob.getlength(p_text) = 0 then
            return false;
        end if;
        select count(*) into l_ok from dual where p_text is json;
        return l_ok = 1;
    end is_json;

    function json_or_null(p_text in clob) return clob
    is
    begin
        return case when is_json(p_text) then p_text end;
    end json_or_null;

    -- 'BD-nnnnn: text' / 'ORA-20000: BD-nnnnn: text' -> 'text'
    function strip_code(p_err in varchar2) return varchar2
    is
    begin
        return regexp_replace(regexp_replace(p_err, '^ORA-\d+: ', ''), '^BD-\d{5}: ', '');
    end strip_code;

    function step_text(p_step in varchar2) return varchar2
    is
    begin
        return case p_step
            when 'PREFLIGHT' then 'checking the image and the API key'
            when 'EXTRACT'   then 'reading the bill'
            when 'NORMALISE' then 'normalising the extracted values'
            when 'VALIDATE'  then 'checking the numbers'
            when 'VERIFY'    then 're-reading flagged fields'
            when 'LEVEL1'    then 'building the Level 1 JSON'
            when 'ANSWER'    then 'answering the questions'
            else 'processing the bill'
        end;
    end step_text;

    -- friendly message for the user: BD- texts as they are, anything else generic
    function friendly(p_err in varchar2, p_step in varchar2) return varchar2
    is
        l_msg varchar2(4000) := regexp_replace(p_err, '^ORA-\d+: ', '');
    begin
        if regexp_like(l_msg, '^BD-\d{5}: ') then
            return substr(l_msg, 11);
        end if;
        return 'An unexpected error occurred while ' || step_text(p_step)
            || '. Please try again; if it keeps failing, the details are in the APEX debug log.';
    end friendly;

    procedure debug_error(p_text in varchar2)
    is
    begin
        apex_debug.error('BD_PIPELINE: %s', substr(p_text, 1, 3800));
    exception
        when others then null;
    end debug_error;

    function bytes_hex(p_blob in blob, p_len in pls_integer, p_off in pls_integer) return varchar2
    is
    begin
        return rawtohex(dbms_lob.substr(p_blob, p_len, p_off));
    end bytes_hex;

    -- image/png | image/jpeg | image/webp | image/gif | null, from the magic bytes
    function sniff_mime(p_blob in blob) return varchar2
    is
        l_hex varchar2(64);
    begin
        if p_blob is null or dbms_lob.getlength(p_blob) < 12 then
            return null;
        end if;
        l_hex := bytes_hex(p_blob, 12, 1);
        return case
            when l_hex like '89504E470D0A1A0A%' then 'image/png'
            when l_hex like 'FFD8FF%'           then 'image/jpeg'
            when l_hex like '52494646________57454250' then 'image/webp'
            when l_hex like '47494638%'         then 'image/gif'
        end;
    end sniff_mime;

    procedure image_size(p_blob in blob, p_mime in varchar2, p_w out number, p_h out number)
    is
        l_len    number;
        l_pos    number := 3;
        l_marker varchar2(2);
        l_seg    number;
    begin
        p_w := null; p_h := null;
        if p_blob is null then
            return;
        end if;
        l_len := dbms_lob.getlength(p_blob);
        if p_mime = 'image/png' and l_len >= 24 then
            p_w := to_number(bytes_hex(p_blob, 4, 17), 'XXXXXXXX');
            p_h := to_number(bytes_hex(p_blob, 4, 21), 'XXXXXXXX');
        elsif p_mime = 'image/jpeg' then
            -- walk the segments up to the first SOFn marker
            while l_pos + 8 <= least(l_len, 4 * 1024 * 1024) loop
                if bytes_hex(p_blob, 1, l_pos) <> 'FF' then
                    return;
                end if;
                l_marker := bytes_hex(p_blob, 1, l_pos + 1);
                if l_marker in ('C0','C1','C2','C3','C5','C6','C7','C9','CA','CB','CD','CE','CF') then
                    p_h := to_number(bytes_hex(p_blob, 2, l_pos + 5), 'XXXX');
                    p_w := to_number(bytes_hex(p_blob, 2, l_pos + 7), 'XXXX');
                    return;
                elsif l_marker = 'FF' then
                    l_pos := l_pos + 1;            -- fill byte
                elsif l_marker in ('D8','01') or l_marker between 'D0' and 'D7' then
                    l_pos := l_pos + 2;            -- no length
                else
                    l_seg := to_number(bytes_hex(p_blob, 2, l_pos + 2), 'XXXX');
                    l_pos := l_pos + 2 + l_seg;
                end if;
            end loop;
        end if;
    exception
        when others then
            p_w := null; p_h := null;
    end image_size;

    function get_prompt(p_name in varchar2) return t_prompt
    is
        l_p t_prompt;
    begin
        select name, version, body
          into l_p.name, l_p.version, l_p.body
          from bd_prompt
         where name = p_name
           and is_active = 'Y';
        -- drop the authoring header comment (<!-- prompt: ... -->) on the first line
        if dbms_lob.substr(l_p.body, 4, 1) = '<!--' then
            l_p.body := regexp_replace(l_p.body, '^<!--.*?-->[[:space:]]*', '', 1, 1, 'n');
        end if;
        return l_p;
    exception
        when no_data_found then
            bd_core.raise_bd('BD-00655', 'The prompt "' || p_name
                || '" is not installed. Run source/scripts/load_prompts.ps1 -Install (06_prompts.sql).');
    end get_prompt;

    function fill(p_text in clob, p_key in varchar2, p_value in clob) return clob
    is
    begin
        if dbms_lob.instr(p_text, '{' || p_key || '}') = 0 then
            return p_text;
        end if;
        return replace(p_text, '{' || p_key || '}', p_value);
    end fill;

    procedure set_status(p_bill_id in number, p_status in varchar2)
    is
    begin
        update bd_bill set status = p_status where bill_id = p_bill_id;
        commit;
    end set_status;

    -- images sent to the model: processed image (else original), then the tiles
    function bill_images(p_bill_id in number) return bd_llm.t_images
    is
        l_imgs bd_llm.t_images;
        l_img  blob;
        l_proc blob;
        l_t1   blob;
        l_t2   blob;
        l_mime varchar2(100);
        n      pls_integer := 0;

        procedure add(p_blob in blob, p_label in varchar2) is
        begin
            if p_blob is null or dbms_lob.getlength(p_blob) = 0 then
                return;
            end if;
            if dbms_lob.getlength(p_blob) > c_model_max_bytes then
                bd_core.raise_bd('BD-00653', 'The ' || p_label || ' is larger than 5 MB, the limit for the model. '
                    || 'Upload it through the app (which resizes it) or resize it below 5 MB.');
            end if;
            n := n + 1;
            l_imgs(n).content   := p_blob;
            l_imgs(n).mime_type := coalesce(sniff_mime(p_blob), l_mime, 'image/jpeg');
        end add;
    begin
        select image, image_proc, tile1, tile2, mime_type
          into l_img, l_proc, l_t1, l_t2, l_mime
          from bd_bill where bill_id = p_bill_id;
        if l_proc is not null and dbms_lob.getlength(l_proc) > 0 then
            add(l_proc, 'processed image');
        else
            add(l_img, 'image');
        end if;
        if n = 0 then
            bd_core.raise_bd('BD-00652', 'This bill has no image to read.');
        end if;
        add(l_t1, 'top crop');
        add(l_t2, 'bottom crop');
        return l_imgs;
    end bill_images;

    procedure save_extraction(
        p_bill_id    in number,
        p_pass_no    in number,
        p_model      in varchar2,
        p_tool_input in clob,
        p_error      in varchar2 default null
    )
    is
        l_info bd_llm.t_call_info := bd_llm.last_call;
        l_req  clob := json_or_null(l_info.request_json);
        l_resp clob := json_or_null(l_info.response_json);
        l_tool clob := json_or_null(p_tool_input);
    begin
        insert into bd_extraction (
            bill_id, pass_no, model, llm_log_id, request_json, response_json, tool_input_json,
            stop_reason, input_tokens, output_tokens, latency_ms, http_status, error_message)
        values (
            p_bill_id, p_pass_no, p_model, l_info.log_id,
            l_req, l_resp, l_tool,
            l_info.stop_reason, l_info.input_tokens, l_info.output_tokens, l_info.latency_ms,
            l_info.http_status, substr(p_error, 1, 4000));
    exception
        when others then
            -- the log row may belong to another bill or be gone: keep the row without it
            insert into bd_extraction (bill_id, pass_no, model, tool_input_json, stop_reason, error_message)
            values (p_bill_id, p_pass_no, p_model, l_tool, l_info.stop_reason,
                    substr(p_error, 1, 4000));
    end save_extraction;

    ----------------------------------------------------------------------------
    -- create_bill
    ----------------------------------------------------------------------------
    function create_bill(
        p_file_name  in varchar2,
        p_mime_type  in varchar2,
        p_image      in blob,
        p_run_id     in number default null,
        p_image_proc in blob   default null,
        p_tile1      in blob   default null,
        p_tile2      in blob   default null
    ) return number
    is
        l_file  varchar2(400) := trim(regexp_substr(p_file_name, '[^/\\]+$'));
        l_code  varchar2(100);
        l_hint  varchar2(10);
        l_mime  varchar2(100) := lower(trim(p_mime_type));
        l_sniff varchar2(100);
        l_size  number;
        l_max   number := bd_core.get_config_num('MAX_UPLOAD_MB', 20) * 1024 * 1024;
        l_w     number;
        l_h     number;
        l_id    number;
    begin
        if l_file is null then
            bd_core.raise_bd('BD-00658', 'The uploaded file has no name.');
        end if;
        l_code := substr(regexp_replace(l_file, '\.[^.]*$', ''), 1, 100);
        if l_code is null then
            bd_core.raise_bd('BD-00658', 'The file name "' || substr(l_file, 1, 100) || '" has no bill name.');
        end if;

        l_size := case when p_image is null then 0 else dbms_lob.getlength(p_image) end;
        if l_size = 0 then
            bd_core.raise_bd('BD-00652', 'The file ' || l_file || ' is empty.');
        end if;
        if l_size > l_max then
            bd_core.raise_bd('BD-00652', 'The file ' || l_file || ' is ' || round(l_size / 1048576, 1)
                || ' MB; the limit is ' || round(l_max / 1048576) || ' MB.');
        end if;

        if l_mime in ('image/jpg', 'image/pjpeg') then
            l_mime := 'image/jpeg';
        elsif l_mime in ('image/x-png') then
            l_mime := 'image/png';
        end if;
        l_sniff := sniff_mime(p_image);
        if l_mime is null or l_mime = 'application/octet-stream' then
            l_mime := l_sniff;
        end if;
        if l_mime is null or l_mime not in ('image/png', 'image/jpeg') then
            bd_core.raise_bd('BD-00651', 'The file ' || l_file || ' is ' || nvl(p_mime_type, 'of an unknown type')
                || '; only PNG and JPEG bill images are accepted.');
        end if;
        if l_sniff is null or l_sniff not in ('image/png', 'image/jpeg') then
            bd_core.raise_bd('BD-00651', 'The file ' || l_file || ' is not a readable PNG or JPEG image.');
        end if;
        l_mime := l_sniff;      -- trust the content over the declared type

        l_hint := case
            when regexp_like(l_code, '^(KESC|KE)([_ -]|$)', 'i') then 'KE'
            when regexp_like(l_code, '^LESCO', 'i') then 'LESCO'
            when regexp_like(l_code, '^IESCO', 'i') then 'IESCO'
        end;

        if p_image_proc is not null and dbms_lob.getlength(p_image_proc) > 0 then
            image_size(p_image_proc, sniff_mime(p_image_proc), l_w, l_h);
        else
            image_size(p_image, l_mime, l_w, l_h);
        end if;

        insert into bd_bill (run_id, bill_code, provider_hint, file_name, mime_type, file_size,
                             image, image_proc, tile1, tile2, img_width, img_height, status)
        values (p_run_id, l_code, l_hint, l_file, l_mime, l_size,
                p_image, p_image_proc, p_tile1, p_tile2, l_w, l_h, 'NEW')
        returning bill_id into l_id;

        if p_run_id is not null then
            update bd_run
               set total_count = (select count(*) from bd_bill b where b.run_id = p_run_id)
             where run_id = p_run_id;
        end if;
        return l_id;
    end create_bill;

    ----------------------------------------------------------------------------
    -- process_bill
    ----------------------------------------------------------------------------
    procedure process_bill(
        p_bill_id in number,
        p_raise   in boolean default false
    )
    is
        l_code    bd_bill.bill_code%type;
        l_run_id  number;
        l_step    varchar2(30) := 'START';
        l_imgs    bd_llm.t_images;
        l_pre     varchar2(4000);
        l_sys     t_prompt;
        l_usr     t_prompt;
        l_tool    t_prompt;
        l_ver     t_prompt;
        l_text    clob;
        l_ti      clob;
        l_ti2     clob;
        l_val     clob;
        l_failed  json_array_t;
        l_model   varchar2(100);
        l_vmodel  varchar2(100);
        l_err     varchar2(4000);
        l_stack   varchar2(4000);
        l_code_e  varchar2(20);
        l_msg     varchar2(4000);
    begin
        begin
            select bill_code, run_id into l_code, l_run_id from bd_bill where bill_id = p_bill_id;
        exception
            when no_data_found then
                bd_core.raise_bd('BD-00654', 'Bill ' || p_bill_id || ' does not exist.');
        end;

        update bd_bill
           set status = 'EXTRACTING', error_code = null, error_message = null,
               processing_started = systimestamp, processing_finished = null
         where bill_id = p_bill_id;
        delete from bd_extraction where bill_id = p_bill_id;
        commit;

        -- pre-flight
        l_step := 'PREFLIGHT';
        l_imgs := bill_images(p_bill_id);
        l_pre  := bd_llm.preflight;
        if l_pre like 'MISSING%' or l_pre like 'NO_SECRET%' then
            bd_core.raise_bd(bd_llm.c_err_auth, case bd_llm.current_provider when 'gemini' then 'Gemini' else 'Anthropic' end || ' API key missing: '
                || regexp_replace(l_pre, '^[A-Z_]+: ', ''));
        end if;
        l_model  := bd_core.get_config_req('EXTRACT_MODEL');
        l_vmodel := bd_core.get_config('VERIFY_MODEL', l_model);
        l_sys  := get_prompt('extract_system');
        l_usr  := get_prompt('extract_user');
        l_tool := get_prompt('record_bill.tool');

        -- pass 1
        l_step := 'EXTRACT';
        l_text := fill(fill(l_usr.body, 'bill_code', l_code), 'image_count', to_char(l_imgs.count));
        l_ti := bd_llm.call_vision(
            p_purpose        => 'EXTRACT',
            p_model          => l_model,
            p_system         => l_sys.body,
            p_user_text      => l_text,
            p_images         => l_imgs,
            p_tool_json      => l_tool.body,
            p_max_tokens     => bd_core.get_config_num('MAX_TOKENS_EXTRACT', 16000),
            p_effort         => bd_core.get_config('EXTRACT_EFFORT'),
            p_bill_id        => p_bill_id,
            p_run_id         => l_run_id,
            p_prompt_name    => l_usr.name,
            p_prompt_version => l_usr.version);
        save_extraction(p_bill_id, 1, l_model, l_ti);

        l_step := 'NORMALISE';
        bd_extract.persist_tool_input(p_bill_id, 1, l_ti);
        l_step := 'VALIDATE';
        l_val := bd_validate.run(p_bill_id);
        commit;                                                  -- VALIDATED

        -- pass 2: targeted re-read
        l_failed := json_object_t.parse(l_val).get_array('failed_fields');
        if l_failed is not null and l_failed.get_size > 0
           and upper(bd_core.get_config('VERIFY_ENABLED', 'Y')) <> 'N' then
            set_status(p_bill_id, 'EXTRACTING');
            l_step := 'VERIFY';
            l_ver  := get_prompt('verify');
            l_text := l_ver.body;
            l_text := fill(l_text, 'pass1_json', l_ti);
            l_text := fill(l_text, 'failed_checks', nvl(bd_validate.failed_checks_text(p_bill_id), '- (none)'));
            l_text := fill(fill(l_text, 'bill_code', l_code), 'image_count', to_char(l_imgs.count));
            begin
                l_ti2 := bd_llm.call_vision(
                    p_purpose        => 'VERIFY',
                    p_model          => l_vmodel,
                    p_system         => l_sys.body,
                    p_user_text      => l_text,
                    p_images         => l_imgs,
                    p_tool_json      => l_tool.body,
                    p_max_tokens     => bd_core.get_config_num('MAX_TOKENS_EXTRACT', 16000),
                    p_effort         => bd_core.get_config('VERIFY_EFFORT'),
                    p_bill_id        => p_bill_id,
                    p_run_id         => l_run_id,
                    p_prompt_name    => l_ver.name,
                    p_prompt_version => l_ver.version);
                save_extraction(p_bill_id, 2, l_vmodel, l_ti2);
                bd_extract.merge_verify(p_bill_id, l_ti2);
            exception
                when others then
                    l_err := sqlerrm;
                    -- key / session problems stop the bill; any other re-read failure keeps pass 1
                    if bd_core.code_from_error(l_err) in (bd_llm.c_err_auth, bd_llm.c_err_session) then
                        raise;
                    end if;
                    save_extraction(p_bill_id, 2, l_vmodel, null,
                        'Re-read failed; the first reading is kept: ' || friendly(l_err, l_step));
                    debug_error('verify pass failed for bill ' || p_bill_id || ': ' || l_err);
            end;
            l_step := 'VALIDATE';
            l_val := bd_validate.run(p_bill_id);
            commit;                                              -- VALIDATED
        end if;

        l_step := 'LEVEL1';
        bd_l1.store(p_bill_id);
        commit;

        set_status(p_bill_id, 'ANSWERING');
        l_step := 'ANSWER';
        bd_qa.answer_all(p_bill_id);
        update bd_bill
           set status = 'ANSWERED', processing_finished = systimestamp
         where bill_id = p_bill_id;
        commit;
    exception
        when others then
            l_err   := substr(sqlerrm, 1, 4000);
            l_stack := substr(dbms_utility.format_error_stack || dbms_utility.format_error_backtrace, 1, 4000);
            rollback;
            if l_code is null then
                raise;                                           -- bill not found
            end if;
            l_code_e := coalesce(bd_core.code_from_error(l_err), 'BD-00650');
            l_msg    := friendly(l_err, l_step);
            debug_error('bill ' || p_bill_id || ' step ' || l_step || ': ' || l_stack);
            if l_step in ('EXTRACT', 'VERIFY') then
                save_extraction(p_bill_id, case when l_step = 'VERIFY' then 2 else 1 end,
                                case when l_step = 'VERIFY' then l_vmodel else l_model end, null, l_msg);
            end if;
            update bd_bill
               set status = 'ERROR', error_code = l_code_e, error_message = l_msg,
                   processing_finished = systimestamp
             where bill_id = p_bill_id;
            commit;
            if p_raise then
                bd_core.raise_bd(l_code_e, l_msg);
            end if;
    end process_bill;

    ----------------------------------------------------------------------------
    procedure reanswer(p_bill_id in number)
    is
        l_l1  bd_bill.l1_json%type;
        l_err varchar2(4000);
        l_msg varchar2(4000);
        l_cd  varchar2(20);
    begin
        begin
            select l1_json into l_l1 from bd_bill where bill_id = p_bill_id;
        exception
            when no_data_found then
                bd_core.raise_bd('BD-00654', 'Bill ' || p_bill_id || ' does not exist.');
        end;
        if l_l1 is null then
            bd_core.raise_bd('BD-00656', 'This bill has not been read yet, so its questions cannot be answered.');
        end if;
        set_status(p_bill_id, 'ANSWERING');
        begin
            bd_qa.answer_all(p_bill_id);
            update bd_bill
               set status = 'ANSWERED', error_code = null, error_message = null
             where bill_id = p_bill_id;
            commit;
        exception
            when others then
                l_err := substr(sqlerrm, 1, 4000);
                rollback;
                debug_error('reanswer bill ' || p_bill_id || ': ' || l_err);
                l_cd  := coalesce(bd_core.code_from_error(l_err), 'BD-00650');
                l_msg := friendly(l_err, 'ANSWER');
                update bd_bill
                   set status = 'ERROR', error_code = l_cd, error_message = l_msg
                 where bill_id = p_bill_id;
                commit;
                bd_core.raise_bd(l_cd, l_msg);
        end;
    end reanswer;

    ----------------------------------------------------------------------------
    function bill_status_json(p_bill_id in number) return clob
    is
        l_out clob;
    begin
        select json_object(
                   'bill_id'       value b.bill_id,
                   'bill_code'     value b.bill_code,
                   'status'        value b.status,
                   'step'          value case b.status
                                             when 'NEW'        then 'Queued'
                                             when 'EXTRACTING' then
                                                 case when exists (select 1 from bd_extraction e
                                                                    where e.bill_id = b.bill_id and e.pass_no = 1
                                                                      and e.tool_input_json is not null)
                                                      then 'Re-reading flagged fields'
                                                      else 'Reading the bill' end
                                             when 'EXTRACTED'  then 'Checking numbers'
                                             when 'VALIDATED'  then 'Checking numbers'
                                             when 'ANSWERING'  then 'Answering questions'
                                             when 'ANSWERED'   then 'Done'
                                             when 'ERROR'      then 'Error'
                                         end,
                   'error_code'    value b.error_code,
                   'error_message' value b.error_message,
                   'flags'         value b.flags_json format json,
                   'l1'            value b.l1_json format json
                   null on null
                   returning clob)
          into l_out
          from bd_bill b
         where b.bill_id = p_bill_id;
        return l_out;
    exception
        when no_data_found then
            bd_core.raise_bd('BD-00654', 'Bill ' || p_bill_id || ' does not exist.');
    end bill_status_json;

    ----------------------------------------------------------------------------
    -- ask: routing
    ----------------------------------------------------------------------------
    function norm_q(p_text in varchar2) return varchar2
    is
    begin
        return lower(trim(regexp_replace(p_text, '[[:space:]]+', ' ')));
    end norm_q;

    -- the question is one of the 12 canonical questions, word for word
    function exact_intent(p_bill_id in number, p_question in varchar2) return varchar2
    is
        l_q varchar2(4000) := norm_q(p_question);
        l_id varchar2(10);
    begin
        for i in 1 .. 12 loop
            if norm_q(bd_qa.question_text('Q' || i)) = l_q then
                return 'Q' || i;
            end if;
        end loop;
        select max(question_id) into l_id
          from bd_question_template
         where lower(trim(regexp_replace(question, '[[:space:]]+', ' '))) = l_q
           and regexp_like(question_id, '^Q([1-9]|1[0-2])$');
        return l_id;
    end exact_intent;

    -- fallback when the router model cannot be reached: keyword rules
    function keyword_intent(p_question in varchar2, p_threshold out number) return varchar2
    is
        l_q varchar2(4000) := norm_q(p_question);
    begin
        p_threshold := null;
        if regexp_like(l_q, '(above|more than|over|exceed\w*) [0-9]+ ?(units|kwh)') then
            p_threshold := to_number(regexp_substr(l_q, '(above|more than|over|exceed\w*) ([0-9]+)', 1, 1, null, 2));
            return 'MONTHS_ABOVE';
        end if;
        return case
            when regexp_like(l_q, 'net.?meter|solar|standard connection') then 'Q1'
            when regexp_like(l_q, 'fuel|fpa|fca') and regexp_like(l_q, 'how much|charg|which month') then 'Q3'
            when regexp_like(l_q, 'late|surcharge|after (the )?due|don.?t pay on time') then 'Q4'
            when regexp_like(l_q, 'same month last year|than last year|last year') then 'Q5'
            when regexp_like(l_q, 'summer|winter') then 'Q7'
            when regexp_like(l_q, 'next month|expect|forecast|predict') then 'Q10'
            when regexp_like(l_q, 'set aside|spread|evenly|budget|save each month') then 'Q11'
            when regexp_like(l_q, 'same units as last month|bill be roughly') then 'Q12'
            when regexp_like(l_q, 'last (3|three) months|gone up or down|going up|going down') then 'Q9'
            when regexp_like(l_q, 'highest|most units|maximum|peak month') then 'Q2'
            when regexp_like(l_q, 'average') then 'Q6'
            when regexp_like(l_q, 'paying every|paid every|been paying|payment history|unpaid') then 'Q8'
            when regexp_like(l_q, 'tax') then 'TAX_SHARE'
        end;
    end keyword_intent;

    procedure parse_route(p_reply in clob, p_intent out varchar2, p_threshold out number)
    is
        l_txt varchar2(32767) := dbms_lob.substr(p_reply, 8000, 1);
        l_js  varchar2(32767);
        l_obj json_object_t;
    begin
        p_intent := null; p_threshold := null;
        l_js := regexp_substr(l_txt, '\{.*\}', 1, 1, 'n');
        if l_js is null then
            return;
        end if;
        l_obj := json_object_t.parse(l_js);
        p_intent := upper(trim(l_obj.get_string('intent')));
        if l_obj.has('threshold') and l_obj.get('threshold').is_number then
            p_threshold := l_obj.get_number('threshold');
        end if;
        if p_intent is null
           or not (regexp_like(p_intent, '^Q([1-9]|1[0-2])$') or p_intent in ('TAX_SHARE', 'MONTHS_ABOVE', 'OTHER')) then
            p_intent := 'OTHER';
        end if;
    exception
        when others then
            p_intent := null;
    end parse_route;

    ----------------------------------------------------------------------------
    -- ask: facts for the grounded answer
    ----------------------------------------------------------------------------
    procedure put_json(p_obj in out nocopy json_object_t, p_key in varchar2, p_json in clob)
    is
    begin
        if p_json is null or dbms_lob.getlength(p_json) = 0 then
            p_obj.put_null(p_key);
        else
            p_obj.put(p_key, json_element_t.parse(p_json));
        end if;
    exception
        when others then
            p_obj.put_null(p_key);
    end put_json;

    function facts_json(p_bill_id in number) return clob
    is
        l_f     json_object_t := json_object_t();
        l_a     json_object_t := json_object_t();
        l_ex    json_object_t := json_object_t();
        l_win   json_object_t;
        l_src   json_object_t;
        l_ca    json_object_t := json_object_t();
        l_code  bd_bill.bill_code%type;
        l_prov  varchar2(10);
        l_fam   varchar2(1);
        l_l1    clob;
        l_extr  clob;
        l_tmp   clob;
        l_prev  bd_analytics.t_months;
        l_incl  bd_analytics.t_months;
        l_m     bd_analytics.t_month;

        type t_keys is table of varchar2(40);
        c_extra constant t_keys := t_keys(
            'customer_type', 'category', 'tariff_category', 'connection_status',
            'net_metering_indicators', 'percent_split', 'subsidy_note', 'summary_lines',
            'payments', 'late_payment', 'redacted_fields', 'history_source',
            'language_notes', 'reading_notes', 'fpa_reference');
    begin
        select bill_code, coalesce(provider, provider_hint), layout_family, l1_json, extract_json
          into l_code, l_prov, l_fam, l_l1, l_extr
          from bd_bill where bill_id = p_bill_id;

        l_f.put('bill_code', l_code);
        l_f.put('provider', l_prov);
        l_f.put('layout_family', l_fam);
        put_json(l_f, 'level1', l_l1);

        select json_arrayagg(json_object(
                   'seq' value seq, 'printed_label' value printed_label, 'section' value section,
                   'type' value line_type, 'amount' value amount, 'units' value units, 'rate' value rate,
                   'ref_period' value to_char(ref_period, 'YYYY-MM'), 'include_in_l1' value include_in_l1)
                   order by seq returning clob)
          into l_tmp from bd_charge_line where bill_id = p_bill_id;
        put_json(l_f, 'charge_lines', nvl(l_tmp, '[]'));

        select json_arrayagg(json_object(
                   'seq' value seq, 'printed_label' value printed_label, 'section' value section,
                   'type' value line_type, 'amount' value amount, 'rate_text' value rate_text,
                   'include_in_l1' value include_in_l1)
                   order by seq returning clob)
          into l_tmp from bd_tax_line where bill_id = p_bill_id;
        put_json(l_f, 'tax_lines', nvl(l_tmp, '[]'));

        select json_arrayagg(json_object(
                   'register' value register_name, 'previous_reading' value previous_reading,
                   'current_reading' value current_reading, 'mf' value mf, 'units' value units, 'mdi' value mdi)
                   order by seq returning clob)
          into l_tmp from bd_meter_register where bill_id = p_bill_id;
        put_json(l_f, 'meter_registers', nvl(l_tmp, '[]'));

        select json_arrayagg(json_object(
                   'source' value source, 'period' value to_char(period, 'YYYY-MM'),
                   'label_printed' value label_printed, 'units' value units,
                   'bill_amount' value bill_amount, 'payment_amount' value payment_amount,
                   'status' value status, 'pay_date' value to_char(pay_date, 'YYYY-MM-DD'))
                   order by source, seq returning clob)
          into l_tmp from bd_history where bill_id = p_bill_id;
        put_json(l_f, 'history', nvl(l_tmp, '[]'));

        select json_arrayagg(json_object(
                   'label' value tier_label, 'surcharge_pct' value surcharge_pct,
                   'surcharge_amount' value surcharge_amount, 'payable_amount' value payable_amount,
                   'date_text' value date_text, 'date' value to_char(tier_date, 'YYYY-MM-DD'))
                   order by seq returning clob)
          into l_tmp from bd_late_tier where bill_id = p_bill_id;
        put_json(l_f, 'late_tiers', nvl(l_tmp, '[]'));

        select json_arrayagg(json_object(
                   'ref_period' value to_char(ref_period, 'YYYY-MM'), 'units' value units,
                   'rate' value rate, 'amount' value amount,
                   'text_translated' value source_text_translated)
                   order by seq returning clob)
          into l_tmp from bd_fpa_ref where bill_id = p_bill_id;
        put_json(l_f, 'fpa_reference', nvl(l_tmp, '[]'));

        -- extract_json extras
        if is_json(l_extr) then
            l_src := json_object_t.parse(l_extr);
            for k in 1 .. c_extra.count loop
                if l_src.has(c_extra(k)) then
                    l_ex.put(c_extra(k), l_src.get(c_extra(k)));
                end if;
            end loop;
        end if;
        l_f.put('extras', l_ex);

        -- precomputed analytics (each part independent: one failure leaves a null)
        begin l_a.put('bill_month', bd_parse.period_to_text(bd_analytics.bill_period(p_bill_id)));
        exception when others then l_a.put_null('bill_month'); end;
        begin l_a.put('current_units', bd_analytics.current_units(p_bill_id));
        exception when others then l_a.put_null('current_units'); end;
        begin l_a.put('usage_history_source', bd_analytics.usage_source(p_bill_id));
        exception when others then l_a.put_null('usage_history_source'); end;
        begin l_a.put('effective_rate_pkr_per_unit', bd_analytics.effective_rate(p_bill_id));
        exception when others then l_a.put_null('effective_rate_pkr_per_unit'); end;

        begin
            l_prev := bd_analytics.history_window(p_bill_id, 'N');
            l_win := json_object_t();
            put_json(l_win, 'months', bd_analytics.months_json(l_prev));
            put_json(l_win, 'stats', bd_analytics.stats_json(bd_analytics.stats(l_prev)));
            l_a.put('window_without_current_month', l_win);
        exception when others then l_a.put_null('window_without_current_month'); end;

        begin
            l_incl := bd_analytics.history_window(p_bill_id, 'Y');
            l_win := json_object_t();
            put_json(l_win, 'months', bd_analytics.months_json(l_incl));
            put_json(l_win, 'stats', bd_analytics.stats_json(bd_analytics.stats(l_incl)));
            l_a.put('window_with_current_month', l_win);

            l_win := json_object_t();
            put_json(l_win, 'summer_jun_aug', bd_analytics.stats_json(bd_analytics.stats(bd_analytics.season(l_incl, 'SUMMER'))));
            put_json(l_win, 'summer_months', bd_analytics.months_json(bd_analytics.season(l_incl, 'SUMMER')));
            put_json(l_win, 'winter_dec_feb', bd_analytics.stats_json(bd_analytics.stats(bd_analytics.season(l_incl, 'WINTER'))));
            put_json(l_win, 'winter_months', bd_analytics.months_json(bd_analytics.season(l_incl, 'WINTER')));
            l_a.put('seasons_with_current_month', l_win);

            put_json(l_a, 'last_3_months_with_current', bd_analytics.months_json(bd_analytics.last_n(l_incl, 3)));
        exception when others then l_a.put_null('window_with_current_month'); end;

        begin
            l_m := bd_analytics.same_month_last_year(p_bill_id);
            if l_m.period is null then
                l_a.put_null('same_month_last_year');
            else
                l_win := json_object_t();
                l_win.put('period', bd_parse.period_to_text(l_m.period));
                l_win.put('units', l_m.units);
                l_win.put('bill_amount', l_m.bill_amount);
                l_a.put('same_month_last_year', l_win);
            end if;
        exception when others then l_a.put_null('same_month_last_year'); end;

        begin put_json(l_a, 'forecast_next_month', bd_analytics.forecast_json(bd_analytics.forecast(p_bill_id)));
        exception when others then l_a.put_null('forecast_next_month'); end;

        begin
            l_win := json_object_t();
            l_win.put('source', bd_analytics.payment_source(p_bill_id));
            put_json(l_win, 'months', bd_analytics.months_json(bd_analytics.classify_payments(p_bill_id)));
            l_a.put('payments', l_win);
        exception when others then l_a.put_null('payments'); end;

        begin put_json(l_a, 'tax_share', bd_qa.answer_extra(p_bill_id, 'TAX_SHARE').facts_json);
        exception when others then l_a.put_null('tax_share'); end;

        l_f.put('analytics', l_a);

        -- the 12 code-built answers
        for r in (select question_id, answer from bd_answer
                   where bill_id = p_bill_id and question_id is not null
                   order by to_number(substr(question_id, 2))) loop
            l_ca.put(r.question_id, dbms_lob.substr(r.answer, 8000, 1));
        end loop;
        l_f.put('canonical_answers', l_ca);

        return l_f.to_clob;
    end facts_json;

    -- numbers in the answer that do not occur in the facts (integers <= 31 ignored)
    function unverified_numbers(p_answer in clob, p_facts in clob) return varchar2
    is
        l_facts clob := replace(p_facts, ',', '');
        l_tok   varchar2(100);
        l_num   varchar2(100);
        l_out   varchar2(4000);
        i       pls_integer := 1;
    begin
        loop
            l_tok := regexp_substr(p_answer, '[0-9][0-9,]*(\.[0-9]+)?', 1, i);
            exit when l_tok is null or i > 200;
            i := i + 1;
            l_num := replace(l_tok, ',', '');
            if instr(l_num, '.') > 0 then
                l_num := rtrim(rtrim(l_num, '0'), '.');
            end if;
            continue when instr(l_num, '.') = 0 and to_number(l_num default null on conversion error) <= 31;
            if dbms_lob.instr(l_facts, l_num) = 0 and instr(nvl(l_out, ' '), l_tok) = 0 then
                l_out := substr(l_out || case when l_out is not null then ', ' end || l_tok, 1, 3000);
            end if;
        end loop;
        return l_out;
    end unverified_numbers;

    ----------------------------------------------------------------------------
    function ask(
        p_bill_id  in number,
        p_question in varchar2
    ) return clob
    is
        l_q         varchar2(4000) := substr(trim(p_question), 1, 4000);
        l_l1        clob;
        l_run_id    number;
        l_intent    varchar2(20);
        l_threshold number;
        l_reply     clob;
        l_router    t_prompt;
        l_sys       t_prompt;
        l_model     varchar2(100) := bd_core.get_config('CHAT_MODEL', 'claude-haiku-5-5');
        l_used_llm  boolean := false;
        l_log_id    number;
        l_route_note varchar2(400);
        l_a         bd_qa.t_answer;
        l_source    varchar2(20) := 'CANONICAL';
        l_facts     clob;
        l_bad       varchar2(4000);
        l_out       json_object_t := json_object_t();
        l_info      bd_llm.t_call_info;
    begin
        if l_q is null then
            bd_core.raise_bd('BD-00657', 'Please type a question.');
        end if;
        begin
            select l1_json, run_id into l_l1, l_run_id from bd_bill where bill_id = p_bill_id;
        exception
            when no_data_found then
                bd_core.raise_bd('BD-00654', 'Bill ' || p_bill_id || ' does not exist.');
        end;
        if l_l1 is null then
            bd_core.raise_bd('BD-00656', 'This bill has not been read yet, so questions about it cannot be answered.');
        end if;

        -- 1) route
        l_intent := exact_intent(p_bill_id, l_q);
        if l_intent is not null then
            l_route_note := 'matched a standard question word for word';
        else
            begin
                l_router := get_prompt('router');
                l_reply := bd_llm.call_text(
                    p_purpose        => 'ROUTE',
                    p_model          => l_model,
                    p_system         => l_router.body,
                    p_user_text      => l_q,
                    p_max_tokens     => 2048,
                    p_effort         => bd_core.get_config('ROUTER_EFFORT', 'low'),
                    p_bill_id        => p_bill_id,
                    p_run_id         => l_run_id,
                    p_prompt_name    => l_router.name,
                    p_prompt_version => l_router.version);
                l_info := bd_llm.last_call;
                l_log_id := l_info.log_id;
                parse_route(l_reply, l_intent, l_threshold);
                l_intent := nvl(l_intent, 'OTHER');
                l_route_note := 'routed by ' || l_model;
            exception
                when others then
                    -- router unavailable (no key, overloaded...): keyword rules, else give up
                    l_intent := keyword_intent(l_q, l_threshold);
                    if l_intent is null then
                        raise;
                    end if;
                    l_route_note := 'routed by keyword rules (router model unavailable: '
                                    || nvl(bd_core.code_from_error(sqlerrm), 'error') || ')';
            end;
        end if;

        -- 2) canonical builders / 3) grounded answer
        if regexp_like(l_intent, '^Q([1-9]|1[0-2])$') then
            l_a := bd_qa.answer_canonical(p_bill_id, l_intent);
        elsif l_intent in ('TAX_SHARE', 'MONTHS_ABOVE') then
            l_a := bd_qa.answer_extra(p_bill_id, l_intent,
                                      case when l_intent = 'MONTHS_ABOVE' then nvl(l_threshold, 200) end);
        else
            l_intent := 'OTHER';
            l_source := 'LLM';
            l_used_llm := true;
            l_facts := facts_json(p_bill_id);
            l_sys := get_prompt('answer_system');
            l_reply := bd_llm.call_text(
                p_purpose        => 'ANSWER',
                p_model          => l_model,
                p_system         => l_sys.body,
                p_user_text      => '<facts>' || chr(10) || l_facts || chr(10) || '</facts>' || chr(10)
                                    || '<question>' || chr(10) || l_q || chr(10) || '</question>',
                p_max_tokens     => 4096,
                p_effort         => bd_core.get_config('ANSWER_EFFORT'),
                p_bill_id        => p_bill_id,
                p_run_id         => l_run_id,
                p_prompt_name    => l_sys.name,
                p_prompt_version => l_sys.version);
            l_info := bd_llm.last_call;
                l_log_id := l_info.log_id;
            if l_reply is null or trim(dbms_lob.substr(l_reply, 4000, 1)) is null then
                bd_core.raise_bd('BD-00659', 'The model returned an empty answer. Please try again.');
            end if;
            l_a.question_id := 'OTHER';
            l_a.answer_text := trim(dbms_lob.substr(l_reply, 32767, 1));
            l_a.is_estimate := case when regexp_like(l_a.answer_text, '(^|[^[:alpha:]])estimate:', 'i') then 'Y' else 'N' end;
            l_a.facts_json  := l_facts;
            l_bad := unverified_numbers(l_a.answer_text, l_facts);
            l_a.method_note := 'Answered by ' || l_model || ' using only the facts read from this bill and the '
                || 'numbers computed by code (history windows, averages, forecast, payments); the model was told '
                || 'not to calculate.'
                || case when l_bad is not null
                        then ' Check: these numbers are not in the facts and should be verified: ' || l_bad || '.' end;
        end if;
        l_a.method_note := substr(l_a.method_note || ' (' || l_route_note || ')', 1, 4000);
        l_facts := json_or_null(l_a.facts_json);

        insert into bd_answer (bill_id, question_id, intent, question, answer, method_note, is_estimate,
                               facts_json, source, model, llm_log_id)
        values (p_bill_id, null,
                case when regexp_like(l_intent, '^Q([1-9]|1[0-2])$') then l_intent else 'OTHER' end,
                l_q, l_a.answer_text, l_a.method_note, nvl(l_a.is_estimate, 'N'),
                l_facts, l_source,
                case when l_used_llm or l_log_id is not null then l_model end, l_log_id);
        commit;

        l_out.put('answer', l_a.answer_text);
        l_out.put('intent', l_intent);
        l_out.put('source', l_source);
        l_out.put('is_estimate', nvl(l_a.is_estimate, 'N'));
        l_out.put('method_note', l_a.method_note);
        if is_json(l_a.facts_json) then
            l_out.put('facts', json_element_t.parse(l_a.facts_json));
        else
            l_out.put('facts', json_object_t());
        end if;
        return l_out.to_clob;
    end ask;

    ----------------------------------------------------------------------------
    function preflight_json return clob
    is
        l_pre    varchar2(4000);
        l_state  varchar2(30);
        l_ok     boolean;
        l_out    json_object_t := json_object_t();
        l_models json_object_t := json_object_t();
        l_prom   json_object_t := json_object_t();
        l_ver    number;
        l_prompt_ok boolean := true;
        type t_names is table of varchar2(40);
        c_names constant t_names := t_names('extract_system', 'extract_user', 'record_bill.tool', 'verify',
                                            'router', 'answer_system');
    begin
        begin
            l_pre := bd_llm.preflight;
        exception
            when others then
                l_pre := 'ERROR: ' || strip_code(sqlerrm);
        end;
        l_state := regexp_substr(l_pre, '^[A-Z_]+');
        l_out.put('credential', l_state);
        l_out.put('credential_detail', regexp_replace(l_pre, '^[A-Z_]+: ', ''));

        -- the key's presence cannot be seen: one real call, cached. Package state is per
        -- DB session and ORDS pools sessions, so a successful call of any kind in the
        -- last 30 minutes (BD_LLM_LOG, shared) also counts as OK.
        if l_state = 'UNKNOWN' then
            if g_ping is null or g_ping_at < sysdate - 30 / 1440 then
                g_ping := null;
                for r in (select model from bd_llm_log
                           where http_status = 200
                             and created_on > systimestamp - interval '30' minute
                           order by created_on desc
                           fetch first 1 row only) loop
                    g_ping    := 'OK: ' || r.model || ' answered recently (no new test call).';
                    g_ping_at := sysdate;
                end loop;
            end if;
            if g_ping is null then
                g_ping    := bd_llm.ping;
                g_ping_at := sysdate;
            end if;
            l_out.put('ping', g_ping);
        else
            l_out.put_null('ping');
        end if;

        l_models.put('extract', bd_core.get_config('EXTRACT_MODEL'));
        l_models.put('verify',  bd_core.get_config('VERIFY_MODEL'));
        l_models.put('chat',    bd_core.get_config('CHAT_MODEL'));
        l_out.put('models', l_models);

        for i in 1 .. c_names.count loop
            select max(version) into l_ver from bd_prompt where name = c_names(i) and is_active = 'Y';
            if l_ver is null then
                l_prom.put_null(c_names(i));
                if c_names(i) in ('extract_system', 'extract_user', 'record_bill.tool') then
                    l_prompt_ok := false;
                end if;
            else
                l_prom.put(c_names(i), 'v' || l_ver);
            end if;
        end loop;
        l_out.put('prompts', l_prom);

        l_ok := (l_state = 'OK' or (l_state = 'UNKNOWN' and g_ping like 'OK%'))
                and bd_core.get_config('EXTRACT_MODEL') is not null
                and bd_core.get_config('CHAT_MODEL') is not null
                and l_prompt_ok;
        l_out.put('ok', l_ok);
        return l_out.to_clob;
    end preflight_json;

end bd_pipeline;
/
