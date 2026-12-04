create or replace package body bd_llm
as
    ----------------------------------------------------------------------------
    -- state
    ----------------------------------------------------------------------------
    g_last         t_call_info;
    g_own_session  boolean := false;

    c_max_status_tries constant pls_integer := 3;   -- 429/529/5xx
    c_max_timeouts     constant pls_integer := 1;   -- timeout retried once
    c_nl               constant varchar2(1) := chr(10);

    ----------------------------------------------------------------------------
    -- helpers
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

    function credential_static_id return varchar2
    is
    begin
        return bd_core.get_config('WEB_CREDENTIAL', 'BD_ANTHROPIC');
    end credential_static_id;

    -- 'error.message' of an Anthropic error body, else the start of the body
    function api_error_message(p_body in clob) return varchar2
    is
        l_obj json_object_t;
        l_err json_object_t;
    begin
        if p_body is null then
            return null;
        end if;
        if is_json(p_body) then
            l_obj := json_object_t.parse(p_body);
            if l_obj.has('error') and l_obj.get('error').is_object then
                l_err := treat(l_obj.get('error') as json_object_t);
                return substr(l_err.get_string('type') || ': ' || l_err.get_string('message'), 1, 1000);
            end if;
        end if;
        return substr(dbms_lob.substr(p_body, 1000, 1), 1, 1000);
    end api_error_message;

    function credential_count(p_static_id in varchar2) return number
    is
        l_cnt number;
    begin
        select count(*)
          into l_cnt
          from apex_workspace_credentials
         where static_id = p_static_id;
        return l_cnt;
    end credential_count;

    ----------------------------------------------------------------------------
    -- APEX session
    ----------------------------------------------------------------------------
    procedure ensure_apex_session(
        p_app_id   in number   default null,
        p_username in varchar2 default 'BD_BATCH'
    )
    is
        l_app_id number := coalesce(p_app_id, bd_core.get_config_num('APP_ID', 102));
    begin
        if apex_application.g_flow_id is not null then
            return;
        end if;
        apex_session.create_session(
            p_app_id   => l_app_id,
            p_page_id  => 1,
            p_username => coalesce(p_username, 'BD_BATCH'));
        g_own_session := true;
    exception
        when others then
            bd_core.raise_bd(c_err_session,
                'Could not create an APEX session for application ' || l_app_id ||
                ' (needed for the Web Credential): ' || substr(sqlerrm, 1, 500));
    end ensure_apex_session;

    procedure end_apex_session
    is
    begin
        if g_own_session then
            g_own_session := false;
            apex_session.delete_session;
        end if;
    exception
        when others then
            null;   -- session already gone
    end end_apex_session;

    ----------------------------------------------------------------------------
    -- builders
    ----------------------------------------------------------------------------
    function to_base64(p_blob in blob) return clob
    is
        l_b64 clob;
    begin
        if p_blob is null or dbms_lob.getlength(p_blob) = 0 then
            return null;
        end if;
        l_b64 := apex_web_service.blob2clobbase64(p_blob => p_blob, p_newlines => 'N', p_padding => 'Y');
        if dbms_lob.instr(l_b64, chr(10)) > 0 or dbms_lob.instr(l_b64, chr(13)) > 0 then
            l_b64 := replace(replace(l_b64, chr(13)), chr(10));
        end if;
        return l_b64;
    end to_base64;

    function build_request(
        p_model      in varchar2,
        p_system     in clob,
        p_messages   in clob,
        p_tools      in clob     default null,
        p_max_tokens in number   default 4096,
        p_effort     in varchar2 default null,
        p_strict     in boolean  default false
    ) return clob
    is
        l_req    json_object_t := json_object_t();
        l_tools  json_array_t;
        l_tool   json_object_t;
        l_choice json_object_t;
        l_cfg    json_object_t;
    begin
        if p_model is null then
            bd_core.raise_bd(c_err_input, 'No model given.');
        end if;
        if not is_json(p_messages) then
            bd_core.raise_bd(c_err_input, 'Messages are not valid JSON.');
        end if;

        l_req.put('model', p_model);
        l_req.put('max_tokens', coalesce(p_max_tokens, 4096));
        if p_system is not null and dbms_lob.getlength(p_system) > 0 then
            l_req.put('system', p_system);
        end if;
        l_req.put('messages', json_array_t.parse(p_messages));

        if p_tools is not null and dbms_lob.getlength(p_tools) > 0 then
            if not is_json(p_tools) then
                bd_core.raise_bd(c_err_input, 'Tool definition is not valid JSON.');
            end if;
            if ltrim(dbms_lob.substr(p_tools, 20, 1)) like '[%' then
                l_tools := json_array_t.parse(p_tools);
            else
                l_tools := json_array_t();
                l_tools.append(json_object_t.parse(p_tools));
            end if;
            if p_strict then
                for i in 0 .. l_tools.get_size - 1 loop
                    l_tool := treat(l_tools.get(i) as json_object_t);
                    l_tool.put('strict', true);
                end loop;
            end if;
            l_req.put('tools', l_tools);
            l_choice := json_object_t();
            l_choice.put('type', 'auto');           -- never forced (400 on 5.5 models)
            l_req.put('tool_choice', l_choice);
        end if;

        if p_effort is not null then
            l_cfg := json_object_t();
            l_cfg.put('effort', lower(p_effort));
            l_req.put('output_config', l_cfg);
        end if;
        -- no temperature / top_p / top_k by design (CLAUDE.md)
        return l_req.to_clob;
    end build_request;

    function build_vision_messages(
        p_user_text  in clob,
        p_images     in t_images,
        p_extra_text in varchar2 default null
    ) return clob
    is
        l_msgs    json_array_t  := json_array_t();
        l_msg     json_object_t := json_object_t();
        l_content json_array_t  := json_array_t();
        l_block   json_object_t;
        l_src     json_object_t;
    begin
        if p_images.count = 0 then
            bd_core.raise_bd(c_err_input, 'No images given for the vision call.');
        end if;
        for i in 1 .. p_images.count loop
            if p_images(i).content is null or dbms_lob.getlength(p_images(i).content) = 0 then
                bd_core.raise_bd(c_err_input, 'Image ' || i || ' is empty.');
            end if;
            l_src := json_object_t();
            l_src.put('type', 'base64');
            l_src.put('media_type', lower(coalesce(p_images(i).mime_type, 'image/jpeg')));
            l_src.put('data', to_base64(p_images(i).content));
            l_block := json_object_t();
            l_block.put('type', 'image');
            l_block.put('source', l_src);
            l_content.append(l_block);
        end loop;

        l_block := json_object_t();
        l_block.put('type', 'text');
        l_block.put('text', coalesce(p_user_text, to_clob(' ')));
        l_content.append(l_block);

        if p_extra_text is not null then
            l_block := json_object_t();
            l_block.put('type', 'text');
            l_block.put('text', p_extra_text);
            l_content.append(l_block);
        end if;

        l_msg.put('role', 'user');
        l_msg.put('content', l_content);
        l_msgs.append(l_msg);
        return l_msgs.to_clob;
    end build_vision_messages;

    function text_messages(p_user_text in clob) return clob
    is
        l_msgs    json_array_t  := json_array_t();
        l_msg     json_object_t := json_object_t();
        l_content json_array_t  := json_array_t();
        l_block   json_object_t := json_object_t();
    begin
        l_block.put('type', 'text');
        l_block.put('text', coalesce(p_user_text, to_clob(' ')));
        l_content.append(l_block);
        l_msg.put('role', 'user');
        l_msg.put('content', l_content);
        l_msgs.append(l_msg);
        return l_msgs.to_clob;
    end text_messages;

    function strip_images(p_request_json in clob) return clob
    is
        l_req     json_object_t;
        l_msgs    json_array_t;
        l_msg     json_object_t;
        l_content json_array_t;
        l_block   json_object_t;
        l_src     json_object_t;
        l_data    clob;
        l_len     number;
        l_pad     pls_integer;
        l_tail    varchar2(2);
    begin
        if not is_json(p_request_json) then
            return p_request_json;
        end if;
        l_req := json_object_t.parse(p_request_json);
        if not l_req.has('messages') or not l_req.get('messages').is_array then
            return p_request_json;
        end if;
        l_msgs := l_req.get_array('messages');
        for m in 0 .. l_msgs.get_size - 1 loop
            continue when not l_msgs.get(m).is_object;
            l_msg := treat(l_msgs.get(m) as json_object_t);
            continue when not l_msg.has('content') or not l_msg.get('content').is_array;
            l_content := l_msg.get_array('content');
            for c in 0 .. l_content.get_size - 1 loop
                continue when not l_content.get(c).is_object;
                l_block := treat(l_content.get(c) as json_object_t);
                if l_block.get_string('type') in ('image', 'document')
                   and l_block.has('source') and l_block.get('source').is_object then
                    l_src := l_block.get_object('source');
                    if l_src.get_string('type') = 'base64' and l_src.has('data') then
                        l_data := l_src.get_clob('data');
                        l_len  := coalesce(dbms_lob.getlength(l_data), 0);
                        l_tail := case when l_len >= 2 then dbms_lob.substr(l_data, 2, l_len - 1) end;
                        l_pad  := case when l_tail = '==' then 2 when l_tail like '_=' then 1 else 0 end;
                        l_src.put('data', '<image ' || to_char(trunc(l_len / 4) * 3 - l_pad) || ' bytes>');
                    end if;
                end if;
            end loop;
        end loop;
        return l_req.to_clob;
    end strip_images;

    ----------------------------------------------------------------------------
    -- error mapping
    ----------------------------------------------------------------------------
    function error_for_status(p_status in number, p_body in clob) return varchar2
    is
        l_api varchar2(1000) := api_error_message(p_body);
        l_sfx varchar2(1100) := case when l_api is not null then ' API says: ' || l_api end;
    begin
        return case
            when p_status = 401 then
                c_err_auth || ': Anthropic API key missing or invalid (HTTP 401). '
                || 'Set it with source/scripts/set_credential.ps1 (Web Credential ' || credential_static_id || ').'
            when p_status = 403 then
                c_err_auth || ': The API key is not allowed to use this model or endpoint (HTTP 403).' || l_sfx
            when p_status = 400 then
                c_err_bad_request || ': The API rejected the request or the image (HTTP 400).' || l_sfx
            when p_status = 413 then
                c_err_too_large || ': Image too large for the API (HTTP 413). '
                || 'Keep each image under about 5 MB (long edge 2000-2400 px).'
            when p_status = 429 then
                c_err_overloaded || ': Still rate-limited by the Anthropic API after retries (HTTP 429). Try again in a minute.'
            when p_status = 529 then
                c_err_overloaded || ': The Anthropic API is still overloaded after retries (HTTP 529). Try again shortly.'
            when p_status >= 500 then
                c_err_overloaded || ': The Anthropic API had a server error after retries (HTTP ' || p_status || ').' || l_sfx
            else
                c_err_http || ': Unexpected HTTP ' || nvl(to_char(p_status), 'error')
                || ' from the Anthropic API.' || l_sfx
        end;
    end error_for_status;

    -- raise an error text 'BD-nnnnn: msg' built above
    procedure raise_text(p_text in varchar2)
    is
    begin
        bd_core.raise_bd(substr(p_text, 1, 8), substr(p_text, 11));
    end raise_text;

    ----------------------------------------------------------------------------
    -- HTTP core: one logical call with retries; logs every attempt
    ----------------------------------------------------------------------------
    function http_call(
        p_purpose        in varchar2,
        p_model          in varchar2,
        p_request        in clob,
        p_prompt_text    in clob,
        p_bill_id        in number,
        p_run_id         in number,
        p_prompt_name    in varchar2,
        p_prompt_version in number,
        p_check_stop     in boolean default true
    ) return clob
    is
        l_url       varchar2(1000) := bd_core.get_config('ANTHROPIC_URL', 'https://api.anthropic.com/v1/messages');
        l_version   varchar2(100)  := bd_core.get_config('ANTHROPIC_VERSION', '2023-06-01');
        l_timeout   number         := bd_core.get_config_num('HTTP_TIMEOUT_S', 180);
        l_cred      varchar2(255)  := credential_static_id;
        l_stripped  clob           := strip_images(p_request);
        l_resp      clob;
        l_status    number;
        l_t0        timestamp with time zone;
        l_ms        number;
        l_status_tries pls_integer := 0;
        l_timeouts  pls_integer := 0;
        l_attempt   pls_integer := 0;
        l_err_stack varchar2(4000);
        l_is_timeout boolean;
        l_err_text  varchar2(4000);
        l_obj       json_object_t;
        l_usage     json_object_t;
        l_stop      varchar2(50);
        l_in_tok    number;
        l_out_tok   number;
        l_req_id    varchar2(200);
        l_retry_s   number;
        l_retry     boolean;

        procedure log_attempt(p_err in varchar2)
        is
        begin
            g_last.log_id := bd_core.log_llm(
                p_purpose        => p_purpose,
                p_model          => p_model,
                p_bill_id        => p_bill_id,
                p_run_id         => p_run_id,
                p_prompt_name    => p_prompt_name,
                p_prompt_version => p_prompt_version,
                p_prompt_text    => p_prompt_text,
                p_request_json   => l_stripped,
                p_response_text  => l_resp,
                p_response_json  => l_resp,
                p_input_tokens   => l_in_tok,
                p_output_tokens  => l_out_tok,
                p_latency_ms     => l_ms,
                p_http_status    => l_status,
                p_error_code     => case when p_err is not null then substr(p_err, 1, 8) end,
                p_error_message  => case when p_err is not null then substr(p_err, 11) end,
                p_stop_reason    => l_stop);
        end log_attempt;
    begin
        g_last := null;
        g_last.request_json := l_stripped;
        ensure_apex_session;

        -- pre-flight: credential must exist (no API call, key never read)
        if credential_count(l_cred) = 0 then
            l_err_text := c_err_auth || ': Anthropic API key missing: the Web Credential ' || l_cred
                       || ' does not exist. Run source/scripts/set_credential.ps1 with ANTHROPIC_API_KEY in .env.';
            log_attempt(l_err_text);
            raise_text(l_err_text);
        end if;

        loop
            l_attempt   := l_attempt + 1;
            l_resp      := null;
            l_status    := null;
            l_stop      := null;
            l_in_tok    := null;
            l_out_tok   := null;
            l_req_id    := null;
            l_err_text  := null;
            l_is_timeout := false;
            l_retry     := false;

            apex_web_service.clear_request_headers;
            apex_web_service.set_request_headers(
                p_name_01  => 'content-type',      p_value_01 => 'application/json',
                p_name_02  => 'anthropic-version', p_value_02 => l_version,
                p_reset    => true);

            l_t0 := systimestamp;
            begin
                l_resp := apex_web_service.make_rest_request(
                    p_url                  => l_url,
                    p_http_method          => 'POST',
                    p_body                 => p_request,
                    p_transfer_timeout     => l_timeout,
                    p_wallet_path          => 'system:',
                    p_credential_static_id => l_cred);
                l_status := apex_web_service.g_status_code;
            exception
                when others then
                    l_err_stack := substr(dbms_utility.format_error_stack, 1, 4000);
                    l_is_timeout := regexp_like(l_err_stack, 'ORA-29276|transfer timeout|timed out|timeout', 'i');
            end;
            l_ms := round(extract(day from (systimestamp - l_t0)) * 86400000
                        + extract(hour from (systimestamp - l_t0)) * 3600000
                        + extract(minute from (systimestamp - l_t0)) * 60000
                        + extract(second from (systimestamp - l_t0)) * 1000);

            -- response headers: request-id, retry-after
            begin
                for i in 1 .. apex_web_service.g_headers.count loop
                    if lower(apex_web_service.g_headers(i).name) = 'request-id' then
                        l_req_id := substr(apex_web_service.g_headers(i).value, 1, 200);
                    elsif lower(apex_web_service.g_headers(i).name) = 'retry-after' then
                        l_retry_s := to_number(apex_web_service.g_headers(i).value default null on conversion error);
                    end if;
                end loop;
            exception
                when others then null;
            end;

            if l_status is not null and is_json(l_resp) then
                l_obj := json_object_t.parse(l_resp);
                l_stop := substr(l_obj.get_string('stop_reason'), 1, 50);
                if l_obj.has('usage') and l_obj.get('usage').is_object then
                    l_usage   := l_obj.get_object('usage');
                    l_in_tok  := l_usage.get_number('input_tokens');
                    l_out_tok := l_usage.get_number('output_tokens');
                end if;
            end if;

            -- classify
            if l_status is null then
                if l_is_timeout and l_timeouts < c_max_timeouts then
                    l_timeouts := l_timeouts + 1;
                    l_retry := true;
                    l_err_text := c_err_timeout || ': Timeout after ' || l_timeout || ' s; retrying once.';
                elsif l_is_timeout then
                    l_err_text := c_err_timeout || ': The Anthropic API did not answer within '
                               || l_timeout || ' s (tried twice).';
                elsif regexp_like(l_err_stack, 'credential', 'i') then
                    l_err_text := c_err_auth || ': Anthropic API key missing or not usable (Web Credential '
                               || l_cred || '): ' || substr(l_err_stack, 1, 500);
                else
                    l_err_text := c_err_http || ': Could not reach the Anthropic API: ' || substr(l_err_stack, 1, 800);
                end if;
            elsif l_status in (429, 529) or l_status >= 500 then
                l_status_tries := l_status_tries + 1;
                if l_status_tries < c_max_status_tries then
                    l_retry := true;
                    l_err_text := c_err_overloaded || ': HTTP ' || l_status || '; retry ' || l_status_tries || '.';
                else
                    l_err_text := error_for_status(l_status, l_resp);
                end if;
            elsif l_status between 200 and 299 then
                if p_check_stop and l_stop = 'refusal' then
                    l_err_text := c_err_refusal || ': The model declined to process this request (stop_reason refusal).'
                               || case when l_obj.has('stop_details')
                                       then ' ' || substr(l_obj.get('stop_details').to_string, 1, 500) end;
                elsif p_check_stop and l_stop in ('max_tokens', 'model_context_window_exceeded') then
                    l_err_text := c_err_truncated || ': The model output was truncated (stop_reason ' || l_stop
                               || ', max_tokens too small).';
                end if;
            else
                l_err_text := error_for_status(l_status, l_resp);
            end if;

            g_last.http_status   := l_status;
            g_last.stop_reason   := l_stop;
            g_last.input_tokens  := l_in_tok;
            g_last.output_tokens := l_out_tok;
            g_last.latency_ms    := l_ms;
            g_last.attempts      := l_attempt;
            g_last.request_id    := l_req_id;
            g_last.response_json := l_resp;
            log_attempt(l_err_text);

            if l_retry then
                if l_status is not null then
                    dbms_session.sleep(least(greatest(coalesce(l_retry_s, power(2, l_status_tries)), 1), 30));
                end if;
                l_retry_s := null;
                continue;
            end if;

            if l_err_text is not null then
                raise_text(l_err_text);
            end if;
            return l_resp;
        end loop;
    end http_call;

    ----------------------------------------------------------------------------
    -- response helpers
    ----------------------------------------------------------------------------
    -- first tool_use block's input (JSON object text) or null
    function first_tool_input(p_response in clob) return clob
    is
        l_obj     json_object_t := json_object_t.parse(p_response);
        l_content json_array_t;
        l_block   json_object_t;
    begin
        if not l_obj.has('content') or not l_obj.get('content').is_array then
            return null;
        end if;
        l_content := l_obj.get_array('content');
        for i in 0 .. l_content.get_size - 1 loop
            if l_content.get(i).is_object then
                l_block := treat(l_content.get(i) as json_object_t);
                if l_block.get_string('type') = 'tool_use' and l_block.has('input') then
                    return l_block.get('input').to_clob;
                end if;
            end if;
        end loop;
        return null;
    end first_tool_input;

    function concat_text(p_response in clob) return clob
    is
        l_obj     json_object_t := json_object_t.parse(p_response);
        l_content json_array_t;
        l_block   json_object_t;
        l_out     clob;
    begin
        if not l_obj.has('content') or not l_obj.get('content').is_array then
            return null;
        end if;
        l_content := l_obj.get_array('content');
        for i in 0 .. l_content.get_size - 1 loop
            if l_content.get(i).is_object then
                l_block := treat(l_content.get(i) as json_object_t);
                if l_block.get_string('type') = 'text' then
                    l_out := l_out || l_block.get_clob('text');
                end if;
            end if;
        end loop;
        return l_out;
    end concat_text;

    ----------------------------------------------------------------------------
    -- calls
    ----------------------------------------------------------------------------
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
    ) return clob
    is
        l_req clob := build_request(p_model, p_system, p_messages, p_tools, p_max_tokens, p_effort, p_strict);
    begin
        return http_call(p_purpose, p_model, l_req,
                         p_system || c_nl || '--- messages ---' || c_nl || strip_images(p_messages),
                         p_bill_id, p_run_id, p_prompt_name, p_prompt_version);
    end call_messages;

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
    ) return clob
    is
    begin
        return call_messages(
            p_purpose        => p_purpose,
            p_model          => p_model,
            p_system         => p_system,
            p_messages       => p_messages.to_clob,
            p_tools          => p_tools,
            p_max_tokens     => p_max_tokens,
            p_effort         => p_effort,
            p_bill_id        => p_bill_id,
            p_run_id         => p_run_id,
            p_prompt_name    => p_prompt_name,
            p_prompt_version => p_prompt_version,
            p_strict         => p_strict);
    end call_messages;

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
    ) return clob
    is
        l_tool_name varchar2(200);
        l_extra     varchar2(1000);
        l_strict    boolean := true;
        l_resp      clob;
        l_input     clob;
        l_prompt    clob := p_system || c_nl || '--- user ---' || c_nl || p_user_text;
    begin
        if not is_json(p_tool_json) then
            bd_core.raise_bd(c_err_input, 'Tool definition is not valid JSON.');
        end if;
        l_tool_name := json_object_t.parse(p_tool_json).get_string('name');

        for l_try in 1 .. 2 loop
            begin
                l_resp := http_call(
                    p_purpose, p_model,
                    build_request(p_model, p_system,
                                  build_vision_messages(p_user_text, p_images, l_extra),
                                  p_tool_json, p_max_tokens, p_effort, l_strict),
                    l_prompt || case when l_extra is not null then c_nl || l_extra end,
                    p_bill_id, p_run_id, p_prompt_name, p_prompt_version);
            exception
                when others then
                    -- the strict grammar could not be compiled: retry once without strict
                    if l_strict and sqlerrm like '%' || c_err_bad_request || '%'
                       and regexp_like(sqlerrm, 'strict|schema|grammar', 'i') then
                        l_strict := false;
                        l_resp := http_call(
                            p_purpose, p_model,
                            build_request(p_model, p_system,
                                          build_vision_messages(p_user_text, p_images, l_extra),
                                          p_tool_json, p_max_tokens, p_effort, l_strict),
                            l_prompt, p_bill_id, p_run_id, p_prompt_name, p_prompt_version);
                    else
                        raise;
                    end if;
            end;

            l_input := first_tool_input(l_resp);
            if l_input is not null then
                return l_input;
            end if;
            l_extra := 'You did not call the tool. Call the `' || l_tool_name
                    || '` tool now, exactly once, with every key present. Do not answer in plain text.';
        end loop;

        bd_core.raise_bd(c_err_no_tool,
            'The model did not call the ' || l_tool_name || ' tool (tried twice, last stop_reason '
            || g_last.stop_reason || ').');
    end call_vision;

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
    ) return clob
    is
        l_resp clob;
    begin
        l_resp := http_call(
            p_purpose, p_model,
            build_request(p_model, p_system, text_messages(p_user_text), null, p_max_tokens, p_effort),
            p_system || c_nl || '--- user ---' || c_nl || p_user_text,
            p_bill_id, p_run_id, p_prompt_name, p_prompt_version);
        return concat_text(l_resp);
    end call_text;

    function last_call return t_call_info
    is
    begin
        return g_last;
    end last_call;

    ----------------------------------------------------------------------------
    -- pre-flight
    ----------------------------------------------------------------------------
    function preflight return varchar2
    is
        l_cred   varchar2(255) := credential_static_id;
        l_type   varchar2(200);
        l_secret number;
    begin
        ensure_apex_session;
        begin
            select credential_type
              into l_type
              from apex_workspace_credentials
             where static_id = l_cred
               and rownum = 1;
        exception
            when no_data_found then
                return 'MISSING: Web Credential ' || l_cred
                    || ' does not exist. Run source/scripts/set_credential.ps1 with ANTHROPIC_API_KEY in .env.';
        end;

        -- secret presence only (never the value); internal table may not be visible
        begin
            execute immediate
                q'[select count(*) from apex_260200.wwv_credentials
                    where static_id = :1 and client_secret is not null
                      and security_group_id = apex_application.get_security_group_id]'
                into l_secret using l_cred;
        exception
            when others then
                l_secret := null;
        end;

        return case
            when l_secret is null then
                'UNKNOWN: Web Credential ' || l_cred || ' exists (' || l_type
                || '); whether it holds a key cannot be read here. Use bd_llm.ping to test the key.'
            when l_secret = 0 then
                'NO_SECRET: Web Credential ' || l_cred || ' exists but has no key. Run source/scripts/set_credential.ps1.'
            else
                'OK: Web Credential ' || l_cred || ' exists (' || l_type || ') and has a key.'
        end;
    end preflight;

    function ping return varchar2
    is
        l_model varchar2(100) := bd_core.get_config('CHAT_MODEL', 'claude-haiku-5-5');
        l_resp  clob;
    begin
        l_resp := http_call(
            'TEST', l_model,
            build_request(l_model, null, text_messages('Reply with the single word: pong'), null, 16, null),
            'ping', null, null, 'ping', 1,
            p_check_stop => false);
        return 'OK: ' || l_model || ' answered (HTTP ' || g_last.http_status || ', '
            || g_last.latency_ms || ' ms, stop_reason ' || g_last.stop_reason || ').';
    exception
        when others then
            return 'ERROR: ' || regexp_replace(sqlerrm, '^ORA-20000: ', '');
    end ping;

end bd_llm;
/
