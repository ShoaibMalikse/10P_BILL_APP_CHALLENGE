create or replace package body bd_core
as
    ----------------------------------------------------------------------------
    function get_config(
        p_key     in varchar2,
        p_default in varchar2 default null
    ) return varchar2
    is
        l_value bd_config.config_value%type;
    begin
        select config_value
          into l_value
          from bd_config
         where config_key = upper(trim(p_key));
        return coalesce(l_value, p_default);
    exception
        when no_data_found then
            return p_default;
    end get_config;

    ----------------------------------------------------------------------------
    function get_config_req(p_key in varchar2) return varchar2
    is
        l_value bd_config.config_value%type := get_config(p_key);
    begin
        if l_value is null then
            raise_bd(c_err_config_missing,
                     'Configuration value ' || upper(trim(p_key)) || ' is missing.');
        end if;
        return l_value;
    end get_config_req;

    ----------------------------------------------------------------------------
    function get_config_num(
        p_key     in varchar2,
        p_default in number default null
    ) return number
    is
        l_value bd_config.config_value%type := get_config(p_key);
        l_num   number;
    begin
        if l_value is null then
            return p_default;
        end if;
        l_num := to_number(trim(l_value) default null on conversion error,
                           '99999999999999999999D9999999999',
                           'NLS_NUMERIC_CHARACTERS=''.,''');
        if l_num is null then
            raise_bd(c_err_config_number,
                     'Configuration value ' || upper(trim(p_key)) || ' is not a number.');
        end if;
        return l_num;
    end get_config_num;

    ----------------------------------------------------------------------------
    procedure set_config(
        p_key         in varchar2,
        p_value       in varchar2,
        p_description in varchar2 default null
    )
    is
        l_key       bd_config.config_key%type := upper(trim(p_key));
        l_is_secret bd_config.is_secret%type;
    begin
        begin
            select is_secret into l_is_secret from bd_config where config_key = l_key;
        exception
            when no_data_found then l_is_secret := 'N';
        end;
        if l_is_secret = 'Y' and p_value is not null then
            raise_bd(c_err_config_secret,
                     'Configuration key ' || l_key || ' is secret; its value cannot be stored in a table.');
        end if;

        merge into bd_config c
        using (select l_key as config_key from dual) s
           on (c.config_key = s.config_key)
         when matched then update
              set c.config_value = p_value,
                  c.description  = coalesce(p_description, c.description)
         when not matched then insert (config_key, config_value, description)
              values (l_key, p_value, p_description);
    end set_config;

    ----------------------------------------------------------------------------
    function bd_code(p_code in varchar2) return varchar2
    is
        l_digits varchar2(100) := regexp_replace(upper(trim(p_code)), '^BD-?', '');
    begin
        if p_code is null then
            return 'BD-00000';
        end if;
        if regexp_like(l_digits, '^\d{1,5}$') then
            return 'BD-' || lpad(l_digits, 5, '0');
        end if;
        return 'BD-' || substr(l_digits, 1, 20);
    end bd_code;

    ----------------------------------------------------------------------------
    procedure raise_bd(p_code in varchar2, p_msg in varchar2)
    is
    begin
        raise_application_error(c_app_error,
                                substr(bd_code(p_code) || ': ' || p_msg, 1, 2000));
    end raise_bd;

    ----------------------------------------------------------------------------
    function code_from_error(p_message in varchar2) return varchar2
    is
    begin
        return regexp_substr(p_message, 'BD-\d{5}');
    end code_from_error;

    ----------------------------------------------------------------------------
    function sha256(p_text in clob) return varchar2
    is
        l_hash  varchar2(64);
        l_chunk varchar2(4000);
    begin
        if p_text is null or dbms_lob.getlength(p_text) = 0 then
            return null;
        end if;
        -- DBMS_CRYPTO through dynamic SQL, so the package also compiles in schemas
        -- without EXECUTE on it (e.g. an apex.oracle.com workspace).
        begin
            execute immediate 'begin :h := lower(rawtohex(dbms_crypto.hash(:t, 4))); end;'   -- 4 = HASH_SH256
                using out l_hash, in p_text;
            return l_hash;
        exception
            when others then
                -- Fallback: SHA-256 chained over 1000-character chunks (stable identity
                -- hash for prompt texts; not equal to a plain SHA-256 of the whole text).
                l_hash := null;
                for i in 0 .. ceil(dbms_lob.getlength(p_text) / 1000) - 1 loop
                    l_chunk := dbms_lob.substr(p_text, 1000, i * 1000 + 1);
                    select lower(rawtohex(standard_hash(l_hash || l_chunk, 'SHA256'))) into l_hash from dual;
                end loop;
                return l_hash;
        end;
    end sha256;

    ----------------------------------------------------------------------------
    function current_user_name return varchar2
    is
    begin
        return coalesce(sys_context('APEX$SESSION', 'APP_USER'),
                        sys_context('USERENV', 'SESSION_USER'));
    end current_user_name;

    ----------------------------------------------------------------------------
    -- null when the text is not valid JSON (keeps the IS JSON check happy)
    function json_or_null(p_text in clob) return clob
    is
        l_ok number;
    begin
        if p_text is null or dbms_lob.getlength(p_text) = 0 then
            return null;
        end if;
        select count(*) into l_ok from dual where p_text is json;
        return case when l_ok = 1 then p_text end;
    end json_or_null;

    ----------------------------------------------------------------------------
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
    ) return number
    is
        pragma autonomous_transaction;
        l_id      bd_llm_log.log_id%type;
        l_purpose bd_llm_log.purpose%type := upper(trim(p_purpose));
        l_req     clob := json_or_null(p_request_json);
        l_resp    clob := json_or_null(p_response_json);
        l_hash    bd_llm_log.prompt_hash%type := coalesce(p_prompt_hash, sha256(p_prompt_text));
    begin
        if l_purpose is null or l_purpose not in
           ('EXTRACT','VERIFY','ROUTE','ANSWER','POLISH','EXPLAIN','CHAT','TEST','OTHER') then
            l_purpose := 'OTHER';
        end if;

        insert into bd_llm_log (
            bill_id, run_id, purpose, model, prompt_name, prompt_version,
            prompt_hash, prompt_text, request_json, response_text, response_json,
            input_tokens, output_tokens, latency_ms, http_status,
            error_code, error_message, stop_reason)
        values (
            p_bill_id, p_run_id, l_purpose, substr(p_model, 1, 100),
            substr(p_prompt_name, 1, 100), p_prompt_version,
            l_hash, p_prompt_text,
            l_req, p_response_text, l_resp,
            p_input_tokens, p_output_tokens, p_latency_ms, p_http_status,
            substr(p_error_code, 1, 20), substr(p_error_message, 1, 4000),
            substr(p_stop_reason, 1, 50))
        returning log_id into l_id;

        commit;
        return l_id;
    exception
        when others then
            rollback;
            raise;
    end log_llm;

end bd_core;
/
