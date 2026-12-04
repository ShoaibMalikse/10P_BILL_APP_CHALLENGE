--------------------------------------------------------------------------------
-- 03_ords_module.sql  --  ORDS REST API for the Utility Bill Decoder (re-runnable)
--
--   Base URL : http://localhost:81/ords/billclg/bd/v1/      (module bd.v1)
--   Token URL: http://localhost:81/ords/billclg/oauth/token (client credentials)
--
-- Security
--   * privilege BD_API_PRIVILEGE (role BD_API_ROLE) protects /bd/v1/*
--   * OAuth2 client "bd_cli" (grant type client_credentials) holds that role
--   * the client SECRET is never a literal in this file. Pass it as the first
--     script argument (substitution variable &1):
--         ./source/scripts/sql.ps1 -Cmd "@source/db/03_ords_module.sql <secret>"
--     - first install with no argument: a random secret is generated and printed
--       ONCE so it can be copied into .env (ORDS_CLIENT_SECRET)
--     - re-run with no argument: the existing secret is left untouched
--     - re-run with an argument: the secret is rotated to that value
--   * client_id: select client_id from user_ords_clients where name = 'bd_cli';
--
-- Always-on auth (no dev bypass): the CLI fetches a token first.
--
-- Error contract: every handler answers JSON {"error":"BD-nnnnn","message":".."}
-- with 400 / 404 / 500, never ORA- text. BD-007xx is owned by BD_REST below.
--------------------------------------------------------------------------------
whenever sqlerror exit failure rollback
set define '&'
set verify off
set feedback off
set serveroutput on size unlimited
set sqlblanklines on

-- &1 = optional client secret (empty when not given)
column 1 new_value 1 noprint
select '' "1" from dual where 1=0;

prompt == BD_REST helper package

create or replace package bd_rest authid definer as
    -- Helper for the ORDS handlers of module bd.v1 (error mapping, output, APEX session).
    c_err_bad_id    constant varchar2(8) := 'BD-00701';  -- id is not a number            (400)
    c_err_no_bill   constant varchar2(8) := 'BD-00702';  -- bill not found                (404)
    c_err_no_run    constant varchar2(8) := 'BD-00703';  -- run not found                 (404)
    c_err_bad_body  constant varchar2(8) := 'BD-00704';  -- missing/invalid request body  (400)
    c_err_internal  constant varchar2(8) := 'BD-00705';  -- unexpected server error       (500)

    -- Route id (text) -> number; raises BD-00701 when it is not a positive integer.
    function to_id(p_text in varchar2) return number;
    procedure require_bill(p_bill_id in number);
    procedure require_run(p_run_id in number);

    -- Image MIME: Content-Type when image/png|jpeg, else derived from the file name.
    function image_mime(p_file_name in varchar2, p_content_type in varchar2) return varchar2;
    -- Raises BD-00704 unless the header value is a non-blank file name.
    function require_file_name(p_file_name in varchar2) return varchar2;

    -- Output (call exactly once per request).
    procedure send_json(p_body in clob, p_status in pls_integer default 200);
    procedure send_csv(p_body in clob);
    -- Map an error text (sqlerrm) to status + JSON error body and send it.
    procedure fail(p_sqlerrm in varchar2);

    -- APEX session for handlers that need APEX_WEB_SERVICE / web credentials.
    procedure apex_on;
    procedure apex_off;
end bd_rest;
/

create or replace package body bd_rest as

    procedure put_clob(p_body in clob) is
        l_len pls_integer := nvl(dbms_lob.getlength(p_body), 0);
        l_pos pls_integer := 1;
        l_n   pls_integer;
    begin
        while l_pos <= l_len loop
            l_n := least(8000, l_len - l_pos + 1);   -- 8000 chars <= 32000 bytes
            htp.prn(dbms_lob.substr(p_body, l_n, l_pos));
            l_pos := l_pos + l_n;
        end loop;
    end put_clob;

    function to_id(p_text in varchar2) return number is
    begin
        if p_text is null or not regexp_like(p_text, '^[0-9]{1,18}$') then
            raise_application_error(-20000, c_err_bad_id || ': "' || substr(p_text, 1, 40) || '" is not a valid id');
        end if;
        return to_number(p_text);
    end to_id;

    procedure require_bill(p_bill_id in number) is
        l_n pls_integer;
    begin
        select count(*) into l_n from bd_bill where bill_id = p_bill_id;
        if l_n = 0 then
            raise_application_error(-20000, c_err_no_bill || ': Bill ' || p_bill_id || ' not found');
        end if;
    end require_bill;

    procedure require_run(p_run_id in number) is
        l_n pls_integer;
    begin
        select count(*) into l_n from bd_run where run_id = p_run_id;
        if l_n = 0 then
            raise_application_error(-20000, c_err_no_run || ': Run ' || p_run_id || ' not found');
        end if;
    end require_run;

    function require_file_name(p_file_name in varchar2) return varchar2 is
    begin
        if trim(p_file_name) is null then
            raise_application_error(-20000, c_err_bad_body || ': Header X-File-Name is required (e.g. KESC_0002.png)');
        end if;
        return trim(p_file_name);
    end require_file_name;

    function image_mime(p_file_name in varchar2, p_content_type in varchar2) return varchar2 is
        l_ct  varchar2(200) := lower(trim(regexp_substr(p_content_type, '^[^;]+')));
        l_ext varchar2(20)  := lower(regexp_substr(p_file_name, '\.([A-Za-z0-9]+)$', 1, 1, null, 1));
    begin
        if l_ct in ('image/png', 'image/jpeg') then
            return l_ct;
        elsif l_ext = 'png' then
            return 'image/png';
        elsif l_ext in ('jpg', 'jpeg') then
            return 'image/jpeg';
        end if;
        return nvl(l_ct, 'application/octet-stream');   -- create_bill rejects it with its own BD code
    end image_mime;

    procedure send_json(p_body in clob, p_status in pls_integer default 200) is
    begin
        owa_util.status_line(p_status, null, false);
        owa_util.mime_header('application/json; charset=utf-8', true);
        put_clob(nvl(p_body, to_clob('{}')));
    end send_json;

    procedure send_csv(p_body in clob) is
    begin
        owa_util.status_line(200, null, false);
        owa_util.mime_header('text/csv; charset=utf-8', true);
        put_clob(p_body);
    end send_csv;

    procedure fail(p_sqlerrm in varchar2) is
        l_code   varchar2(8) := regexp_substr(p_sqlerrm, 'BD-[0-9]{5}');
        l_msg    varchar2(1000);
        l_status pls_integer;
    begin
        if l_code is null then
            -- never leak ORA- text to the client
            l_code   := c_err_internal;
            l_msg    := 'Unexpected server error. Check the bill/run status or the server log.';
            l_status := 500;
        else
            l_msg := trim(regexp_replace(substr(p_sqlerrm, instr(p_sqlerrm, l_code) + 9), '^[:[:space:]]+', ''));
            l_msg := substr(regexp_replace(l_msg, 'ORA-[0-9]{5}.*$', ''), 1, 600);
            l_status := case
                          when l_code in (c_err_no_bill, c_err_no_run)                  then 404
                          when l_code in (c_err_bad_id, c_err_bad_body)                 then 400
                          when l_code in ('BD-00651', 'BD-00652')                       then 400
                          when lower(p_sqlerrm) like '%not found%'                      then 404
                          else 500
                        end;
        end if;
        send_json(to_clob(json_object('error' value l_code, 'message' value l_msg)), l_status);
    end fail;

    procedure apex_on is
    begin
        apex_session.create_session(
            p_app_id   => to_number(nvl(bd_core.get_config('APP_ID'), '102')),
            p_page_id  => 1,
            p_username => 'BD_API');
    end apex_on;

    procedure apex_off is
    begin
        apex_session.delete_session;
    exception when others then null;
    end apex_off;

end bd_rest;
/
show errors

prompt == ORDS schema, privilege and module

declare
    l_n pls_integer;
begin
    -- enable the schema (idempotent)
    ords.enable_schema(
        p_enabled             => true,
        p_schema              => 'BILLCLG',
        p_url_mapping_type    => 'BASE_PATH',
        p_url_mapping_pattern => 'billclg',
        p_auto_rest_auth      => false);

    -- role + privilege (recreate privilege so its mappings are exactly ours)
    select count(*) into l_n from user_ords_roles where name = 'BD_API_ROLE';
    if l_n = 0 then
        ords.create_role(p_role_name => 'BD_API_ROLE');
    end if;

    select count(*) into l_n from user_ords_privileges where name = 'BD_API_PRIVILEGE';
    if l_n > 0 then
        ords.delete_privilege(p_name => 'BD_API_PRIVILEGE');
    end if;
    ords.define_privilege(
        p_privilege_name => 'BD_API_PRIVILEGE',
        p_roles          => owa.vc_arr('BD_API_ROLE'),
        p_patterns       => owa.vc_arr('/bd/v1/*'),
        p_label          => 'Bill Decoder API',
        p_description    => 'Utility Bill Decoder REST API (module bd.v1)');

    -- drop and rebuild the module
    select count(*) into l_n from user_ords_modules where name = 'bd.v1';
    if l_n > 0 then
        ords.delete_module(p_module_name => 'bd.v1');
    end if;
    ords.define_module(
        p_module_name    => 'bd.v1',
        p_base_path      => '/bd/v1/',
        p_items_per_page => 0,
        p_status         => 'PUBLISHED',
        p_comments       => 'Utility Bill Decoder API v1 (OAuth2 client credentials)');
    commit;
end;
/

--------------------------------------------------------------------------------
-- templates + handlers
--------------------------------------------------------------------------------
begin
    ----------------------------------------------------------------- GET /health
    ords.define_template(p_module_name => 'bd.v1', p_pattern => 'health');
    ords.define_handler(
        p_module_name => 'bd.v1', p_pattern => 'health',
        p_method => 'GET', p_source_type => ords.source_type_plsql,
        p_source => q'~
begin
    bd_rest.apex_on;
    bd_rest.send_json(bd_pipeline.preflight_json);
    bd_rest.apex_off;
exception when others then
    declare l_e varchar2(4000) := sqlerrm; begin bd_rest.apex_off; bd_rest.fail(l_e); end;
end;~');

    ----------------------------------------------------------------- /bills
    ords.define_template(p_module_name => 'bd.v1', p_pattern => 'bills');
    ords.define_handler(
        p_module_name => 'bd.v1', p_pattern => 'bills',
        p_method => 'POST', p_source_type => ords.source_type_plsql,
        p_source => q'~
declare
    l_name varchar2(400);
    l_id   number;
    l_code varchar2(400);
    l_img  blob;
begin
    l_name := bd_rest.require_file_name(:file_name);
    l_img := :body;   -- ORDS: :body can be read only once
    if l_img is null or dbms_lob.getlength(l_img) = 0 then
        raise_application_error(-20000, 'BD-00704: Request body is empty; send the raw image bytes');
    end if;
    l_id := bd_pipeline.create_bill(
                p_file_name => l_name,
                p_mime_type => bd_rest.image_mime(l_name, :content_type),
                p_image     => l_img);
    commit;
    select bill_code into l_code from bd_bill where bill_id = l_id;
    bd_rest.send_json(to_clob(json_object('bill_id' value l_id, 'bill_code' value l_code)), 201);
exception when others then
    declare l_e varchar2(4000) := sqlerrm; begin rollback; bd_rest.fail(l_e); end;
end;~');
    ords.define_parameter(p_module_name => 'bd.v1', p_pattern => 'bills', p_method => 'POST',
        p_name => 'X-File-Name', p_bind_variable_name => 'file_name',
        p_source_type => 'HEADER', p_param_type => 'STRING', p_access_method => 'IN');
    ords.define_parameter(p_module_name => 'bd.v1', p_pattern => 'bills', p_method => 'POST',
        p_name => 'Content-Type', p_bind_variable_name => 'content_type',
        p_source_type => 'HEADER', p_param_type => 'STRING', p_access_method => 'IN');

    ----------------------------------------------------------------- /bills/:id
    ords.define_template(p_module_name => 'bd.v1', p_pattern => 'bills/:id');
    ords.define_handler(
        p_module_name => 'bd.v1', p_pattern => 'bills/:id',
        p_method => 'GET', p_source_type => ords.source_type_plsql,
        p_source => q'~
declare
    l_id number;
begin
    l_id := bd_rest.to_id(:id);
    bd_rest.require_bill(l_id);
    bd_rest.send_json(bd_pipeline.bill_status_json(l_id));
exception when others then
    declare l_e varchar2(4000) := sqlerrm; begin bd_rest.fail(l_e); end;
end;~');

    ----------------------------------------------------------------- /bills/:id/process
    ords.define_template(p_module_name => 'bd.v1', p_pattern => 'bills/:id/process');
    ords.define_handler(
        p_module_name => 'bd.v1', p_pattern => 'bills/:id/process',
        p_method => 'POST', p_source_type => ords.source_type_plsql,
        p_source => q'~
declare
    l_id number;
begin
    l_id := bd_rest.to_id(:id);
    bd_rest.require_bill(l_id);
    bd_rest.apex_on;
    bd_pipeline.process_bill(l_id, false);   -- synchronous; errors are stored on the bill
    bd_rest.apex_off;
    bd_rest.send_json(bd_pipeline.bill_status_json(l_id));
exception when others then
    declare l_e varchar2(4000) := sqlerrm; begin bd_rest.apex_off; bd_rest.fail(l_e); end;
end;~');

    ----------------------------------------------------------------- /bills/:id/ask
    ords.define_template(p_module_name => 'bd.v1', p_pattern => 'bills/:id/ask');
    ords.define_handler(
        p_module_name => 'bd.v1', p_pattern => 'bills/:id/ask',
        p_method => 'POST', p_source_type => ords.source_type_plsql,
        p_source => q'~
declare
    l_id number;
    l_q  varchar2(4000);
begin
    l_id := bd_rest.to_id(:id);
    bd_rest.require_bill(l_id);
    begin
        l_q := trim(json_value(:body_text, '$.question' returning varchar2(4000) error on error));
    exception when others then
        raise_application_error(-20000, 'BD-00704: Body must be JSON like {"question":"..."}');
    end;
    if l_q is null then
        raise_application_error(-20000, 'BD-00704: Field "question" is required');
    end if;
    bd_rest.apex_on;
    bd_rest.send_json(bd_pipeline.ask(l_id, l_q));
    bd_rest.apex_off;
exception when others then
    declare l_e varchar2(4000) := sqlerrm; begin bd_rest.apex_off; bd_rest.fail(l_e); end;
end;~');

    ----------------------------------------------------------------- POST /runs
    ords.define_template(p_module_name => 'bd.v1', p_pattern => 'runs');
    ords.define_handler(
        p_module_name => 'bd.v1', p_pattern => 'runs',
        p_method => 'POST', p_source_type => ords.source_type_plsql,
        p_source => q'~
declare
    l_run number;
begin
    l_run := bd_batch.create_run('BATCH');
    commit;
    bd_rest.send_json(to_clob(json_object('run_id' value l_run)), 201);
exception when others then
    declare l_e varchar2(4000) := sqlerrm; begin rollback; bd_rest.fail(l_e); end;
end;~');

    ----------------------------------------------------------------- /runs/:id
    ords.define_template(p_module_name => 'bd.v1', p_pattern => 'runs/:id');
    ords.define_handler(
        p_module_name => 'bd.v1', p_pattern => 'runs/:id',
        p_method => 'GET', p_source_type => ords.source_type_plsql,
        p_source => q'~
declare
    l_id number;
begin
    l_id := bd_rest.to_id(:id);
    bd_rest.require_run(l_id);
    bd_rest.send_json(bd_batch.run_status_json(l_id));
exception when others then
    declare l_e varchar2(4000) := sqlerrm; begin bd_rest.fail(l_e); end;
end;~');

    ----------------------------------------------------------------- /runs/:id/templates
    ords.define_template(p_module_name => 'bd.v1', p_pattern => 'runs/:id/templates');
    ords.define_handler(
        p_module_name => 'bd.v1', p_pattern => 'runs/:id/templates',
        p_method => 'POST', p_source_type => ords.source_type_plsql,
        p_source => q'~
declare
    l_id  number;
    l_l1  clob;
    l_l2  clob;
begin
    l_id := bd_rest.to_id(:id);
    bd_rest.require_run(l_id);
    begin
        select l1, l2 into l_l1, l_l2
          from json_table(:body_text, '$' error on error
                 columns (l1 clob path '$.level1_csv', l2 clob path '$.level2_csv'));
    exception when others then
        raise_application_error(-20000, 'BD-00704: Body must be JSON {"level1_csv":"..","level2_csv":".."}');
    end;
    if l_l1 is null or l_l2 is null then
        raise_application_error(-20000, 'BD-00704: Both level1_csv and level2_csv are required');
    end if;
    bd_batch.load_templates(l_id, l_l1, l_l2);
    commit;
    bd_rest.send_json(to_clob(json_object('run_id' value l_id, 'templates' value 'loaded')));
exception when others then
    declare l_e varchar2(4000) := sqlerrm; begin rollback; bd_rest.fail(l_e); end;
end;~');

    ----------------------------------------------------------------- POST /runs/:id/bills
    ords.define_template(p_module_name => 'bd.v1', p_pattern => 'runs/:id/bills');
    ords.define_handler(
        p_module_name => 'bd.v1', p_pattern => 'runs/:id/bills',
        p_method => 'POST', p_source_type => ords.source_type_plsql,
        p_source => q'~
declare
    l_run  number;
    l_name varchar2(400);
    l_id   number;
    l_code varchar2(400);
    l_img  blob;
begin
    l_run := bd_rest.to_id(:id);
    bd_rest.require_run(l_run);
    l_name := bd_rest.require_file_name(:file_name);
    l_img := :body;   -- ORDS: :body can be read only once
    if l_img is null or dbms_lob.getlength(l_img) = 0 then
        raise_application_error(-20000, 'BD-00704: Request body is empty; send the raw image bytes');
    end if;
    l_id := bd_pipeline.create_bill(
                p_file_name => l_name,
                p_mime_type => bd_rest.image_mime(l_name, :content_type),
                p_image     => l_img,
                p_run_id    => l_run);
    commit;
    select bill_code into l_code from bd_bill where bill_id = l_id;
    bd_rest.send_json(to_clob(json_object('bill_id' value l_id, 'bill_code' value l_code, 'run_id' value l_run)), 201);
exception when others then
    declare l_e varchar2(4000) := sqlerrm; begin rollback; bd_rest.fail(l_e); end;
end;~');
    ords.define_parameter(p_module_name => 'bd.v1', p_pattern => 'runs/:id/bills', p_method => 'POST',
        p_name => 'X-File-Name', p_bind_variable_name => 'file_name',
        p_source_type => 'HEADER', p_param_type => 'STRING', p_access_method => 'IN');
    ords.define_parameter(p_module_name => 'bd.v1', p_pattern => 'runs/:id/bills', p_method => 'POST',
        p_name => 'Content-Type', p_bind_variable_name => 'content_type',
        p_source_type => 'HEADER', p_param_type => 'STRING', p_access_method => 'IN');

    ----------------------------------------------------------------- POST /runs/:id/start
    ords.define_template(p_module_name => 'bd.v1', p_pattern => 'runs/:id/start');
    ords.define_handler(
        p_module_name => 'bd.v1', p_pattern => 'runs/:id/start',
        p_method => 'POST', p_source_type => ords.source_type_plsql,
        p_source => q'~
declare
    l_id number;
begin
    l_id := bd_rest.to_id(:id);
    bd_rest.require_run(l_id);
    bd_batch.start_run(l_id);   -- async: scheduler jobs, poll GET /runs/:id
    commit;
    bd_rest.send_json(bd_batch.run_status_json(l_id), 202);
exception when others then
    declare l_e varchar2(4000) := sqlerrm; begin bd_rest.fail(l_e); end;
end;~');

    ----------------------------------------------------------------- GET /runs/:id/level1.csv, level2.csv, validate
    ords.define_template(p_module_name => 'bd.v1', p_pattern => 'runs/:id/level1.csv');
    ords.define_handler(
        p_module_name => 'bd.v1', p_pattern => 'runs/:id/level1.csv',
        p_method => 'GET', p_source_type => ords.source_type_plsql,
        p_source => q'~
declare
    l_id number;
begin
    l_id := bd_rest.to_id(:id);
    bd_rest.require_run(l_id);
    bd_rest.send_csv(bd_batch.level1_csv(l_id));
exception when others then
    declare l_e varchar2(4000) := sqlerrm; begin bd_rest.fail(l_e); end;
end;~');

    ords.define_template(p_module_name => 'bd.v1', p_pattern => 'runs/:id/level2.csv');
    ords.define_handler(
        p_module_name => 'bd.v1', p_pattern => 'runs/:id/level2.csv',
        p_method => 'GET', p_source_type => ords.source_type_plsql,
        p_source => q'~
declare
    l_id number;
begin
    l_id := bd_rest.to_id(:id);
    bd_rest.require_run(l_id);
    bd_rest.send_csv(bd_batch.level2_csv(l_id));
exception when others then
    declare l_e varchar2(4000) := sqlerrm; begin bd_rest.fail(l_e); end;
end;~');

    ords.define_template(p_module_name => 'bd.v1', p_pattern => 'runs/:id/validate');
    ords.define_handler(
        p_module_name => 'bd.v1', p_pattern => 'runs/:id/validate',
        p_method => 'GET', p_source_type => ords.source_type_plsql,
        p_source => q'~
declare
    l_id number;
begin
    l_id := bd_rest.to_id(:id);
    bd_rest.require_run(l_id);
    bd_rest.send_json(bd_batch.validate_csv(l_id));
exception when others then
    declare l_e varchar2(4000) := sqlerrm; begin bd_rest.fail(l_e); end;
end;~');

    commit;
end;
/

prompt == OAuth2 client (client credentials)

declare
    l_n      pls_integer;
    l_secret varchar2(200) := trim('&1');
    l_new    boolean := false;
    l_shown  boolean := false;
begin
    select count(*) into l_n from user_ords_clients where name = 'bd_cli';
    if l_n = 0 then
        ords_security.register_client(
            p_name            => 'bd_cli',
            p_grant_type      => 'client_credentials',
            p_description     => 'Bill Decoder CLI (generate.ps1 / generate.sh)',
            p_support_email   => 'noreply@example.invalid',
            p_privilege_names => 'BD_API_PRIVILEGE');
        l_new := true;
    end if;
    -- make sure the client holds the role and the privilege
    begin
        ords_security.grant_client_role(p_client_name => 'bd_cli', p_role_name => 'BD_API_ROLE');
    exception when others then null;   -- already granted
    end;

    if l_secret is null and l_new then
        l_secret := rawtohex(dbms_crypto.randombytes(16));
        l_shown  := true;
    end if;
    if l_secret is not null then
        ords_security.register_client_secret(
            p_name          => 'bd_cli',
            p_client_secret => l_secret,
            p_revoke_existing => true,
            p_revoke_sessions => true);
    end if;
    commit;
    if l_shown then
        dbms_output.put_line('GENERATED client secret (shown once, copy to .env as ORDS_CLIENT_SECRET): ' || l_secret);
    elsif l_secret is null then
        dbms_output.put_line('client bd_cli exists; secret left unchanged');
    else
        dbms_output.put_line('client bd_cli secret set from the script argument');
    end if;
end;
/

prompt == result
select 'ORDS_CLIENT_ID=' || client_id as ords_env from user_ords_clients where name = 'bd_cli';
select m.name as module, m.uri_prefix, t.uri_template, h.method
  from user_ords_modules m
  join user_ords_templates t on t.module_id = m.id
  join user_ords_handlers  h on h.template_id = t.id
 where m.name = 'bd.v1'
 order by t.uri_template, h.method;
