--------------------------------------------------------------------------------
-- 00_admin_prereqs.sql  --  run ONCE as a DBA (or as BILLCLG when it has DBA)
--
-- Utility Bill Decoder (10P App Challenge 001)
-- Grants outbound HTTPS to the Anthropic Messages API for:
--   * BILLCLG          (parsing schema; PL/SQL calls via APEX_WEB_SERVICE)
--   * APEX engine user (APEX_WEB_SERVICE / APEX_AI run as the APEX schema)
-- and makes sure BILLCLG may create scheduler jobs.
--
-- Re-runnable: APPEND_HOST_ACE ignores duplicates.
-- Usage (SQLcl):  @source/db/00_admin_prereqs.sql
--------------------------------------------------------------------------------
set serveroutput on
declare
    l_apex_schema varchar2(128);
    procedure grant_host(p_principal in varchar2) is
    begin
        -- CONNECT is port-scoped (443 only)
        dbms_network_acl_admin.append_host_ace(
            host       => 'api.anthropic.com',
            lower_port => 443,
            upper_port => 443,
            ace        => xs$ace_type(
                              privilege_list => xs$name_list('connect'),
                              principal_name => p_principal,
                              principal_type => xs_acl.ptype_db));
        -- RESOLVE cannot carry a port range (ORA-24244)
        dbms_network_acl_admin.append_host_ace(
            host       => 'api.anthropic.com',
            ace        => xs$ace_type(
                              privilege_list => xs$name_list('resolve'),
                              principal_name => p_principal,
                              principal_type => xs_acl.ptype_db));
        dbms_output.put_line('ACL api.anthropic.com:443 -> ' || p_principal);
    end grant_host;
begin
    -- current APEX engine schema (e.g. APEX_260200)
    select schema
      into l_apex_schema
      from dba_registry
     where comp_id = 'APEX';

    grant_host('BILLCLG');
    grant_host(l_apex_schema);
end;
/

-- scheduler jobs for batch runs (no-op if already granted)
grant create job to billclg;

-- verify
select host, lower_port, upper_port, principal, privilege
  from dba_host_aces
 where host = 'api.anthropic.com'
 order by principal, privilege;
