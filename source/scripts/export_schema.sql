--------------------------------------------------------------------------------
-- export_schema.sql  --  Data Pump export of the BILLCLG schema (tables + data,
-- packages, views, triggers, the user and its grants) into DATA_PUMP_DIR.
-- Runs server-side through DBMS_DATAPUMP, so no password goes on a command line.
--   ./source/scripts/sql.ps1 -File source/scripts/export_schema.sql
-- Then copy billclg.dmp from DATA_PUMP_DIR (path: select directory_path from
-- all_directories where directory_name = 'DATA_PUMP_DIR').
-- Not in the dump: the APEX app and Web Credentials (APEX schema), the ORDS
-- module (ORDS_METADATA) and network ACLs. See the import notes in source/README.md.
--------------------------------------------------------------------------------
set serveroutput on
declare
    h  number;
    st varchar2(30);
begin
    h := dbms_datapump.open(operation => 'EXPORT', job_mode => 'SCHEMA',
                            job_name  => 'BD_EXPORT_' || to_char(sysdate, 'HH24MISS'));
    dbms_datapump.add_file(h, 'billclg.dmp', 'DATA_PUMP_DIR', reusefile => 1);
    dbms_datapump.add_file(h, 'billclg_exp.log', 'DATA_PUMP_DIR',
                           filetype => dbms_datapump.ku$_file_type_log_file, reusefile => 1);
    dbms_datapump.metadata_filter(h, 'SCHEMA_EXPR', 'IN (''BILLCLG'')');
    dbms_datapump.start_job(h);
    dbms_datapump.wait_for_job(h, st);
    dbms_output.put_line('JOB STATE ' || st);
end;
/
