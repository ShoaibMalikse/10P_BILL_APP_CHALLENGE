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
    select 'HTTP_WALLET_PATH', 'system:',
           'Wallet for HTTPS calls: system: (OS certificate store) or INSTANCE (APEX instance wallet, e.g. apex.oracle.com).' from dual union all
    select 'HTTP_TIMEOUT_S', '180',
           'APEX_WEB_SERVICE transfer timeout in seconds.' from dual union all
    select 'MAX_TOKENS_EXTRACT', '16000',
           'max_tokens for the extraction and re-read calls.' from dual union all
    select 'APP_ID', '102',
           'APEX application ID (used to create APEX sessions in jobs and ORDS handlers).' from dual union all
    -- provider switch: bd_llm.set_provider copies <PROVIDER>_*_MODEL into the active keys
    select 'MODEL_PROVIDER', 'gemini',
           'Active LLM API: gemini (free tier) or anthropic. Change with bd_llm.set_provider.' from dual union all
    select 'ANTHROPIC_EXTRACT_MODEL', 'claude-sonnet-5-5', 'Extraction model when MODEL_PROVIDER = anthropic.' from dual union all
    select 'ANTHROPIC_VERIFY_MODEL',  'claude-opus-5-5',   'Re-read model when MODEL_PROVIDER = anthropic.' from dual union all
    select 'ANTHROPIC_CHAT_MODEL',    'claude-haiku-5-5',  'Chat/router model when MODEL_PROVIDER = anthropic.' from dual union all
    select 'GEMINI_EXTRACT_MODEL', 'gemini-3.5-flash',
           'Extraction model when MODEL_PROVIDER = gemini (probed: free tier serves Flash and Flash-Lite, not Pro).' from dual union all
    select 'GEMINI_VERIFY_MODEL',  'gemini-3.5-flash',         'Re-read model when MODEL_PROVIDER = gemini.' from dual union all
    select 'GEMINI_CHAT_MODEL',    'gemini-flash-lite-latest', 'Chat/router model when MODEL_PROVIDER = gemini.' from dual union all
    select 'GEMINI_FALLBACK_MODEL', 'gemini-flash-lite-latest',
           'Model used once when the Gemini model is busy (429/5xx) or times out.' from dual union all
    select 'GEMINI_URL', 'https://generativelanguage.googleapis.com/v1beta/models/',
           'Gemini API base; <model>:generateContent is appended.' from dual union all
    select 'GEMINI_WEB_CREDENTIAL', 'BD_GEMINI',
           'Static ID of the APEX Web Credential that holds the x-goog-api-key header.' from dual union all
    select 'GEMINI_MEDIA_RESOLUTION', 'MEDIA_RESOLUTION_HIGH',
           'generationConfig.mediaResolution for bill images (null = API default).' from dual union all
    select 'GEMINI_THINKING_HEADROOM', '8192',
           'Tokens added to max_tokens for Gemini, whose thinking counts toward maxOutputTokens.' from dual
) s
on (c.config_key = s.config_key)
when matched then update
     set c.description = s.description,
         c.is_secret   = 'N'
when not matched then insert (config_key, config_value, description, is_secret)
     values (s.config_key, s.config_value, s.description, 'N');

commit;

-- apply the provider's models to EXTRACT_MODEL / VERIFY_MODEL / CHAT_MODEL
exec bd_llm.set_provider(bd_core.get_config('MODEL_PROVIDER', 'anthropic'))

prompt == BD_CONFIG
set feedback on
select config_key, config_value from bd_config order by config_key;
