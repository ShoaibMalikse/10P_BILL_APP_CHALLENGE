create or replace package body bd_test_llm
as
    ----------------------------------------------------------------------------
    function blob_of(p_raw in raw) return blob
    is
        l_b blob;
    begin
        dbms_lob.createtemporary(l_b, true);
        dbms_lob.writeappend(l_b, utl_raw.length(p_raw), p_raw);
        return l_b;
    end blob_of;

    function big_blob(p_bytes in pls_integer) return blob
    is
        l_b     blob;
        l_chunk raw(3000) := utl_raw.copies(utl_raw.cast_to_raw('ABC'), 1000);
        l_left  pls_integer := p_bytes;
    begin
        dbms_lob.createtemporary(l_b, true);
        while l_left > 0 loop
            dbms_lob.writeappend(l_b, least(l_left, 3000), utl_raw.substr(l_chunk, 1, least(l_left, 3000)));
            l_left := l_left - 3000;
        end loop;
        return l_b;
    end big_blob;

    function jv(p_json in clob, p_path in varchar2) return varchar2
    is
        l_v varchar2(4000);
    begin
        execute immediate 'select ' || case when p_path like '%.size()' then 'to_char(' end
                       || 'json_value(:1, ''' || replace(p_path, '''', '''''') || ''' returning '
                       || case when p_path like '%.size()' then 'number' else 'varchar2(4000)' end
                       || ' null on error)' || case when p_path like '%.size()' then ')' end || ' from dual'
            into l_v using p_json;
        return l_v;
    end jv;

    function has_path(p_json in clob, p_path in varchar2) return boolean
    is
        l_n number;
    begin
        execute immediate 'select count(*) from dual where json_exists(:1, ''' || p_path || ''')'
            into l_n using p_json;
        return l_n = 1;
    end has_path;

    function contains(p_text in clob, p_find in varchar2) return boolean
    is
    begin
        return dbms_lob.instr(p_text, p_find) > 0;
    end contains;

    ----------------------------------------------------------------------------
    procedure test_offline
    is
        l_imgs     bd_llm.t_images;
        l_big      blob := big_blob(6000);
        l_b64      clob;
        l_msgs     clob;
        l_req      clob;
        l_stripped clob;
        l_tool     clob := '{"name":"record_bill","description":"d","input_schema":{"type":"object","additionalProperties":false,"required":["a"],"properties":{"a":{"type":["string","null"]}}}}';
        l_bill_tool clob;
    begin
        bd_test.suite('BD_LLM offline: base64');
        l_b64 := bd_llm.to_base64(l_big);
        bd_test.assert_true('b64 no LF', dbms_lob.instr(l_b64, chr(10)) = 0);
        bd_test.assert_true('b64 no CR', dbms_lob.instr(l_b64, chr(13)) = 0);
        bd_test.assert_eq('b64 length 6000 bytes', dbms_lob.getlength(l_b64), 8000);
        bd_test.assert_eq('b64 round trip',
            dbms_lob.compare(apex_web_service.clobbase642blob(l_b64), l_big), 0);
        bd_test.assert_eq('b64 padding 1 byte', to_char(bd_llm.to_base64(blob_of(hextoraw('41')))), 'QQ==');

        bd_test.suite('BD_LLM offline: vision messages');
        l_imgs(1).content := l_big;                   l_imgs(1).mime_type := 'image/jpeg';
        l_imgs(2).content := blob_of(hextoraw('41')); l_imgs(2).mime_type := 'image/PNG';
        l_imgs(3).content := blob_of(hextoraw('4142'));
        l_msgs := bd_llm.build_vision_messages('read the bill', l_imgs, 'call the tool');
        bd_test.assert_eq('one message',        jv(l_msgs, '$.size()'), '1');
        bd_test.assert_eq('role user',          jv(l_msgs, '$[0].role'), 'user');
        bd_test.assert_eq('5 content blocks',   jv(l_msgs, '$[0].content.size()'), '5');
        bd_test.assert_eq('block 1 image',      jv(l_msgs, '$[0].content[0].type'), 'image');
        bd_test.assert_eq('block 2 image',      jv(l_msgs, '$[0].content[1].type'), 'image');
        bd_test.assert_eq('block 3 image',      jv(l_msgs, '$[0].content[2].type'), 'image');
        bd_test.assert_eq('block 4 text',       jv(l_msgs, '$[0].content[3].type'), 'text');
        bd_test.assert_eq('block 4 user text',  jv(l_msgs, '$[0].content[3].text'), 'read the bill');
        bd_test.assert_eq('block 5 extra text', jv(l_msgs, '$[0].content[4].text'), 'call the tool');
        bd_test.assert_eq('source base64',      jv(l_msgs, '$[0].content[0].source.type'), 'base64');
        bd_test.assert_eq('media_type jpeg',    jv(l_msgs, '$[0].content[0].source.media_type'), 'image/jpeg');
        bd_test.assert_eq('media_type lower',   jv(l_msgs, '$[0].content[1].source.media_type'), 'image/png');
        bd_test.assert_eq('media_type default', jv(l_msgs, '$[0].content[2].source.media_type'), 'image/jpeg');
        bd_test.assert_eq('image 2 data',       jv(l_msgs, '$[0].content[1].source.data'), 'QQ==');
        bd_test.assert_true('image 1 data = base64', contains(l_msgs, dbms_lob.substr(l_b64, 200, 7000)));

        bd_test.suite('BD_LLM offline: request JSON');
        l_req := bd_llm.build_request('claude-sonnet-5-5', 'sys prompt', l_msgs, l_tool, 16000, 'High', true);
        bd_test.assert_true('request is JSON',    has_path(l_req, '$'));
        bd_test.assert_eq('model',                jv(l_req, '$.model'), 'claude-sonnet-5-5');
        bd_test.assert_eq('max_tokens',           jv(l_req, '$.max_tokens'), '16000');
        bd_test.assert_eq('system',               jv(l_req, '$.system'), 'sys prompt');
        bd_test.assert_true('no temperature',     not has_path(l_req, '$.temperature'));
        bd_test.assert_true('no top_p',           not has_path(l_req, '$.top_p'));
        bd_test.assert_true('no top_k',           not has_path(l_req, '$.top_k'));
        bd_test.assert_true('no thinking param',  not has_path(l_req, '$.thinking'));
        bd_test.assert_eq('tool_choice auto',     jv(l_req, '$.tool_choice.type'), 'auto');
        bd_test.assert_true('tool_choice no name', not has_path(l_req, '$.tool_choice.name'));
        bd_test.assert_eq('one tool',             jv(l_req, '$.tools.size()'), '1');
        bd_test.assert_eq('tool name',            jv(l_req, '$.tools[0].name'), 'record_bill');
        bd_test.assert_eq('tool strict true',     jv(l_req, '$.tools[0].strict'), 'true');
        bd_test.assert_eq('effort lower-cased',   jv(l_req, '$.output_config.effort'), 'high');
        bd_test.assert_eq('images before text',   jv(l_req, '$.messages[0].content[3].type'), 'text');
        bd_test.assert_eq('no assistant turn',    jv(l_req, '$.messages.size()'), '1');

        l_req := bd_llm.build_request('claude-haiku-5-5', null, '[{"role":"user","content":"hi"}]', '[' || l_tool || ']');
        bd_test.assert_true('array tools: not strict by default', not has_path(l_req, '$.tools[0].strict'));
        bd_test.assert_true('no system when null',  not has_path(l_req, '$.system'));
        bd_test.assert_true('no output_config',     not has_path(l_req, '$.output_config'));
        bd_test.assert_eq('default max_tokens',     jv(l_req, '$.max_tokens'), '4096');
        l_req := bd_llm.build_request('claude-haiku-5-5', null, '[{"role":"user","content":"hi"}]');
        bd_test.assert_true('no tools -> no tool_choice', not has_path(l_req, '$.tool_choice'));

        begin
            select body into l_bill_tool from bd_prompt where name = 'record_bill.tool' and is_active = 'Y';
            l_req := bd_llm.build_request('claude-sonnet-5-5', 's', l_msgs, l_bill_tool, 16000, null, true);
            bd_test.assert_eq('record_bill tool strict', jv(l_req, '$.tools[0].strict'), 'true');
            bd_test.assert_true('record_bill input_schema kept', has_path(l_req, '$.tools[0].input_schema.properties.fields'));
        exception
            when no_data_found then
                bd_test.assert_true('record_bill.tool loaded in BD_PROMPT', false);
        end;

        bd_test.suite('BD_LLM offline: log stripping');
        l_req := bd_llm.build_request('claude-sonnet-5-5', 's', l_msgs, l_tool, 1000, null, true);
        l_stripped := bd_llm.strip_images(l_req);
        bd_test.assert_eq('img1 placeholder', jv(l_stripped, '$.messages[0].content[0].source.data'), '<image 6000 bytes>');
        bd_test.assert_eq('img2 placeholder', jv(l_stripped, '$.messages[0].content[1].source.data'), '<image 1 bytes>');
        bd_test.assert_eq('img3 placeholder', jv(l_stripped, '$.messages[0].content[2].source.data'), '<image 2 bytes>');
        bd_test.assert_true('no base64 left', not contains(l_stripped, dbms_lob.substr(l_b64, 200, 7000)));
        bd_test.assert_eq('media_type kept',  jv(l_stripped, '$.messages[0].content[0].source.media_type'), 'image/jpeg');
        bd_test.assert_eq('text kept',        jv(l_stripped, '$.messages[0].content[3].text'), 'read the bill');
        bd_test.assert_eq('tools kept',       jv(l_stripped, '$.tools[0].strict'), 'true');
        bd_test.assert_true('stripped is small', dbms_lob.getlength(l_stripped) < 2000);
        bd_test.assert_eq('non-image request unchanged',
            jv(bd_llm.strip_images('{"messages":[{"role":"user","content":"hi"}]}'), '$.messages[0].content'), 'hi');

        bd_test.suite('BD_LLM offline: error mapping');
        bd_test.assert_eq('401', substr(bd_llm.error_for_status(401, '{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}'), 1, 8), 'BD-00201');
        bd_test.assert_eq('400', substr(bd_llm.error_for_status(400, null), 1, 8), 'BD-00202');
        bd_test.assert_true('400 includes API message',
            bd_llm.error_for_status(400, '{"type":"error","error":{"type":"invalid_request_error","message":"Could not process image"}}')
                like '%Could not process image%');
        bd_test.assert_eq('413', substr(bd_llm.error_for_status(413, null), 1, 8), 'BD-00203');
        bd_test.assert_eq('429', substr(bd_llm.error_for_status(429, null), 1, 8), 'BD-00204');
        bd_test.assert_eq('529', substr(bd_llm.error_for_status(529, null), 1, 8), 'BD-00204');
        bd_test.assert_eq('503', substr(bd_llm.error_for_status(503, null), 1, 8), 'BD-00204');
        bd_test.assert_eq('418', substr(bd_llm.error_for_status(418, 'teapot'), 1, 8), 'BD-00209');
        bd_test.assert_eq('Gemini bad key (400) -> auth', substr(bd_llm.error_for_status(400,
            '{"error":{"code":400,"message":"API key not valid. Please pass a valid API key.","status":"INVALID_ARGUMENT"}}'), 1, 8), 'BD-00201');

        bd_test.suite('BD_LLM offline: Gemini adapter');
        declare
            l_g clob;
            l_r clob;
        begin
            l_g := bd_llm.gemini_request(
                bd_llm.build_request('m', 'sys text', l_msgs, l_tool, 1000, 'low', true));
            bd_test.assert_eq('system -> systemInstruction', jv(l_g, '$.systemInstruction.parts[0].text'), 'sys text');
            bd_test.assert_eq('role user', jv(l_g, '$.contents[0].role'), 'user');
            bd_test.assert_eq('image -> inline_data mime', jv(l_g, '$.contents[0].parts[0].inline_data.mime_type'), 'image/jpeg');
            bd_test.assert_true('image data kept', has_path(l_g, '$.contents[0].parts[0].inline_data.data'));
            bd_test.assert_eq('text part after images', jv(l_g, '$.contents[0].parts[3].text'), 'read the bill');
            bd_test.assert_true('tool -> functionDeclarations', has_path(l_g, '$.tools[0].functionDeclarations[0].parametersJsonSchema'));
            bd_test.assert_eq('function call forced (ANY)', jv(l_g, '$.toolConfig.functionCallingConfig.mode'), 'ANY');
            bd_test.assert_eq('effort low -> thinkingLevel low', jv(l_g, '$.generationConfig.thinkingConfig.thinkingLevel'), 'low');
            bd_test.assert_true('maxOutputTokens has thinking headroom', to_number(jv(l_g, '$.generationConfig.maxOutputTokens')) > 1000);
            bd_test.assert_true('no Anthropic keys leak', not has_path(l_g, '$.max_tokens') and not has_path(l_g, '$.tool_choice'));

            l_r := bd_llm.gemini_response('{"candidates":[{"content":{"role":"model","parts":['
                || '{"text":"thinking...","thought":true},{"functionCall":{"name":"record_bill","args":{"a":1}}}]},'
                || '"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":100,"candidatesTokenCount":20,'
                || '"thoughtsTokenCount":30},"modelVersion":"gemini-x","responseId":"r1"}');
            bd_test.assert_eq('functionCall -> tool_use', jv(l_r, '$.content[0].type'), 'tool_use');
            bd_test.assert_eq('tool args -> input', jv(l_r, '$.content[0].input.a'), '1');
            bd_test.assert_eq('thought part skipped', jv(l_r, '$.content.size()'), '1');
            bd_test.assert_eq('stop_reason tool_use', jv(l_r, '$.stop_reason'), 'tool_use');
            bd_test.assert_eq('input_tokens', jv(l_r, '$.usage.input_tokens'), '100');
            bd_test.assert_eq('output_tokens incl. thoughts', jv(l_r, '$.usage.output_tokens'), '50');

            l_r := bd_llm.gemini_response('{"candidates":[{"content":{"parts":[{"text":"partial"}]},"finishReason":"MAX_TOKENS"}]}');
            bd_test.assert_eq('MAX_TOKENS -> max_tokens', jv(l_r, '$.stop_reason'), 'max_tokens');
            l_r := bd_llm.gemini_response('{"promptFeedback":{"blockReason":"SAFETY"}}');
            bd_test.assert_eq('blocked prompt -> refusal', jv(l_r, '$.stop_reason'), 'refusal');
            l_r := bd_llm.gemini_response('{"candidates":[{"content":{"parts":[{"text":"ok"}]},"finishReason":"STOP"}]}');
            bd_test.assert_eq('text STOP -> end_turn', jv(l_r, '$.stop_reason'), 'end_turn');
            bd_test.assert_eq('text block', jv(l_r, '$.content[0].text'), 'ok');
        end;
    end test_offline;

    ----------------------------------------------------------------------------
    procedure test_live
    is
        l_pre    varchar2(4000);
        l_ping   varchar2(4000);
        l_resp   clob;
        l_status number;
        l_err    varchar2(4000);
        l_imgs   bd_llm.t_images;
        l_out    clob;
        l_log    bd_llm_log%rowtype;
        l_max_id number;
    begin
        bd_test.suite('BD_LLM live');
        bd_llm.ensure_apex_session;
        bd_test.assert_eq('APEX session app', to_char(apex_application.g_flow_id),
                          bd_core.get_config('APP_ID', '102'));
        bd_test.assert_eq('APEX session user', v('APP_USER'), 'BD_BATCH');

        l_pre := bd_llm.preflight;
        dbms_output.put_line('  preflight: ' || l_pre);
        l_ping := bd_llm.ping;
        dbms_output.put_line('  ping     : ' || l_ping);
        if l_pre like 'MISSING%' then
            bd_test.assert_eq('ping without key -> BD-00201', substr(l_ping, 1, 15), 'ERROR: BD-00201');
        else
            bd_test.assert_true('ping with key -> OK or mapped error', l_ping like 'OK:%' or l_ping like 'ERROR: BD-002%');
        end if;

        -- unauthenticated raw call: proves TLS + ACL and the real 401 mapping
        apex_web_service.set_request_headers(
            p_name_01 => 'content-type',      p_value_01 => 'application/json',
            p_name_02 => 'anthropic-version', p_value_02 => bd_core.get_config('ANTHROPIC_VERSION', '2023-06-01'),
            p_reset   => true);
        begin
            l_resp := apex_web_service.make_rest_request(
                p_url              => bd_core.get_config('ANTHROPIC_URL'),
                p_http_method      => 'POST',
                p_body             => '{"model":"claude-haiku-5-5","max_tokens":16,"messages":[{"role":"user","content":"hi"}]}',
                p_transfer_timeout => 30,
                p_wallet_path      => nullif(bd_core.get_config('HTTP_WALLET_PATH', 'system:'), 'INSTANCE'));
            l_status := apex_web_service.g_status_code;
        exception
            when others then
                dbms_output.put_line('  raw call failed: ' || substr(sqlerrm, 1, 300));
        end;
        dbms_output.put_line('  raw call without key: HTTP ' || l_status || ' -> '
                             || bd_llm.error_for_status(l_status, l_resp));
        bd_test.assert_eq('raw call without key is 401', l_status, 401);
        bd_test.assert_eq('401 maps to BD-00201', substr(bd_llm.error_for_status(l_status, l_resp), 1, 8), 'BD-00201');

        -- vision call: the logged request must not contain base64
        select nvl(max(log_id), 0) into l_max_id from bd_llm_log;
        l_imgs(1).content := big_blob(4500); l_imgs(1).mime_type := 'image/jpeg';
        begin
            l_out := bd_llm.call_vision(
                p_purpose => 'TEST', p_model => bd_core.get_config('CHAT_MODEL'),
                p_system => 'test', p_user_text => 'test image',
                p_images => l_imgs,
                p_tool_json => '{"name":"t","description":"d","input_schema":{"type":"object","additionalProperties":false,"required":["a"],"properties":{"a":{"type":"string"}}}}',
                p_max_tokens => 64, p_prompt_name => 'bd_test_llm', p_prompt_version => 1);
        exception
            when others then
                l_err := sqlerrm;
        end;
        dbms_output.put_line('  vision call: ' || nvl(substr(l_err, 1, 200), 'returned ' || dbms_lob.substr(l_out, 200, 1)));
        select * into l_log from bd_llm_log
         where log_id = (select max(log_id) from bd_llm_log where log_id > l_max_id);
        bd_test.assert_true('vision call logged', l_log.log_id = bd_llm.last_call().log_id);
        bd_test.assert_eq('log purpose', l_log.purpose, 'TEST');
        if bd_llm.current_provider = 'gemini' then
            bd_test.assert_eq('log placeholder', jv(l_log.request_json, '$.contents[0].parts[0].inline_data.data'), '<image 4500 bytes>');
        else
            bd_test.assert_eq('log placeholder', jv(l_log.request_json, '$.messages[0].content[0].source.data'), '<image 4500 bytes>');
        end if;
        bd_test.assert_true('log has no base64', not contains(l_log.request_json, dbms_lob.substr(bd_llm.to_base64(l_imgs(1).content), 100, 1000)));
        if bd_llm.current_provider = 'gemini' then
            bd_test.assert_eq('log forced call', jv(l_log.request_json, '$.toolConfig.functionCallingConfig.mode'), 'ANY');
        else
            bd_test.assert_eq('log strict', jv(l_log.request_json, '$.tools[0].strict'), 'true');
        end if;
        if l_pre like 'MISSING%' then
            bd_test.assert_eq('vision without key -> BD-00201', l_log.error_code, 'BD-00201');
        end if;

        bd_llm.end_apex_session;
    end test_live;

    ----------------------------------------------------------------------------
    procedure run_all
    is
    begin
        bd_test.reset;
        test_offline;
        test_live;
        bd_test.summary;
    end run_all;

end bd_test_llm;
/
