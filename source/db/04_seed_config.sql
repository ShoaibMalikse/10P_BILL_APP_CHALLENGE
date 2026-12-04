--------------------------------------------------------------------------------
-- 04_seed_config.sql  --  default BD_CONFIG rows (re-runnable MERGE)
--
-- Rule: a key that already exists keeps its VALUE (an admin may have changed
-- it on the Admin page); only its description and is_secret flag are refreshed.
-- To force a default back, use bd_core.set_config(key, value) or delete the row.
-- The Anthropic API key is NOT here: it lives in the APEX Web Credential named
-- by WEB_CREDENTIAL.
--
-- Usage: ./source/scripts/sql.ps1 -File source/db/04_seed_config.sql
--------------------------------------------------------------------------------
whenever sqlerror exit failure rollback
set feedback off

merge into bd_config c
using (
    select 'EXTRACT_MODEL' as config_key, 'claude-sonnet-5-5' as config_value,
           'Model for pass-1 vision extraction (BD_EXTRACT).' as description from dual union all
    select 'VERIFY_MODEL', 'claude-opus-5-5',
           'Model for the pass-2 targeted re-read of failed or low-confidence fields.' from dual union all
    select 'CHAT_MODEL', 'claude-haiku-5-5',
           'Model for question routing, answer polish and free-form chat.' from dual union all
    select 'ANTHROPIC_URL', 'https://api.anthropic.com/v1/messages',
           'Anthropic Messages API endpoint.' from dual union all
    select 'ANTHROPIC_VERSION', '2023-06-01',
           'Value of the anthropic-version HTTP header.' from dual union all
    select 'WEB_CREDENTIAL', 'BD_ANTHROPIC',
           'Static ID of the APEX Web Credential that holds the x-api-key header (the key is never stored in a table).' from dual union all
    select 'HTTP_TIMEOUT_S', '180',
           'APEX_WEB_SERVICE transfer timeout in seconds.' from dual union all
    select 'MAX_TOKENS_EXTRACT', '16000',
           'max_tokens for the extraction and re-read calls.' from dual union all
    select 'APP_ID', '102',
           'APEX application ID (used to create APEX sessions in jobs and ORDS handlers).' from dual
) s
on (c.config_key = s.config_key)
when matched then update
     set c.description = s.description,
         c.is_secret   = 'N'
when not matched then insert (config_key, config_value, description, is_secret)
     values (s.config_key, s.config_value, s.description, 'N');

commit;

prompt == BD_CONFIG
set feedback on
select config_key, config_value from bd_config order by config_key;
