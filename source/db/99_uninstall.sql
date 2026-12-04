--------------------------------------------------------------------------------
-- 99_uninstall.sql  --  drops EVERY BD_ object in schema BILLCLG
--
-- DESTRUCTIVE: all bills, answers and the LLM log are lost. Export BD_LLM_LOG
-- first if you need the trajectory evidence.
--
-- Order: scheduler jobs/programs -> ORDS module bd.v1 -> views -> code
-- (packages, procedures, functions, types) -> tables (children first) ->
-- any BD_ leftover (sequences, synonyms, ...). Re-runnable: missing objects are
-- skipped. The APEX app and the Web Credential are not touched.
--
-- Usage: ./source/scripts/sql.ps1 -File source/db/99_uninstall.sql
--------------------------------------------------------------------------------
set serveroutput on
set feedback off

declare
    type t_names is table of varchar2(128);
    -- children before parents
    l_tables t_names := t_names(
        'BD_ANSWER','BD_FPA_REF','BD_LATE_TIER','BD_HISTORY','BD_TAX_LINE',
        'BD_CHARGE_LINE','BD_METER_REGISTER','BD_FIELD','BD_EXTRACTION',
        'BD_LLM_LOG','BD_BILL','BD_RUN','BD_QUESTION_TEMPLATE','BD_L1_TEMPLATE',
        'BD_PROMPT','BD_CONFIG');

    procedure exec(p_sql in varchar2) is
    begin
        execute immediate p_sql;
        dbms_output.put_line('ok   ' || p_sql);
    exception
        when others then
            dbms_output.put_line('skip ' || p_sql || ' (' || sqlerrm || ')');
    end exec;
begin
    -- scheduler jobs and programs
    for r in (select job_name from user_scheduler_jobs where job_name like 'BD\_%' escape '\') loop
        begin
            dbms_scheduler.drop_job(r.job_name, force => true);
            dbms_output.put_line('ok   drop job ' || r.job_name);
        exception when others then
            dbms_output.put_line('skip drop job ' || r.job_name || ' (' || sqlerrm || ')');
        end;
    end loop;
    for r in (select program_name from user_scheduler_programs where program_name like 'BD\_%' escape '\') loop
        begin
            dbms_scheduler.drop_program(r.program_name, force => true);
            dbms_output.put_line('ok   drop program ' || r.program_name);
        exception when others then
            dbms_output.put_line('skip drop program ' || r.program_name || ' (' || sqlerrm || ')');
        end;
    end loop;

    -- ORDS module (dynamic, so this script runs where ORDS is not installed)
    begin
        execute immediate q'[begin ords.delete_module(p_module_name => 'bd.v1'); end;]';
        dbms_output.put_line('ok   ORDS module bd.v1 deleted');
    exception when others then
        dbms_output.put_line('skip ORDS module bd.v1 (' || sqlerrm || ')');
    end;

    -- views and code
    for r in (select object_name, object_type
                from user_objects
               where object_name like 'BD\_%' escape '\'
                 and object_type in ('VIEW','MATERIALIZED VIEW','PACKAGE','PROCEDURE','FUNCTION','TYPE')
               order by case object_type when 'MATERIALIZED VIEW' then 1 when 'VIEW' then 2
                                         when 'PACKAGE' then 3 when 'PROCEDURE' then 4
                                         when 'FUNCTION' then 5 else 6 end,
                        object_name) loop
        exec('drop ' || r.object_type || ' ' || r.object_name
             || case when r.object_type = 'TYPE' then ' force' end);
    end loop;

    -- tables in dependency order (triggers and indexes go with them)
    for i in 1 .. l_tables.count loop
        exec('drop table if exists ' || l_tables(i) || ' cascade constraints purge');
    end loop;

    -- leftovers: tables added later by other scripts, sequences, synonyms
    for r in (select object_name, object_type
                from user_objects
               where object_name like 'BD\_%' escape '\'
                 and object_type in ('TABLE','SEQUENCE','SYNONYM','TRIGGER')
               order by case object_type when 'TRIGGER' then 1 when 'TABLE' then 2 else 3 end) loop
        exec('drop ' || r.object_type || ' ' || r.object_name
             || case when r.object_type = 'TABLE' then ' cascade constraints purge' end);
    end loop;
end;
/

prompt == remaining BD_ objects (expect none)
-- ORDS module, privilege and OAuth client (created by 03_ords_module.sql)
begin
    begin ords.delete_module(p_module_name => 'bd.v1'); exception when others then null; end;
    begin ords.delete_privilege(p_name => 'BD_API_PRIVILEGE'); exception when others then null; end;
    begin ords.delete_role(p_role_name => 'BD_API_ROLE'); exception when others then null; end;
    begin ords_security.delete_client(p_name => 'bd_cli'); exception when others then null; end;
    commit;
end;
/

set feedback on
select object_type, object_name
  from user_objects
 where object_name like 'BD\_%' escape '\'
 order by 1, 2;
