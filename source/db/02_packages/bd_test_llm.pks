create or replace package bd_test_llm
authid definer
as
    ----------------------------------------------------------------------------
    -- BD_TEST_LLM  --  tests for BD_LLM (uses the BD_TEST assert framework)
    --
    --   set serveroutput on size unlimited
    --   exec bd_test_llm.run_all
    --
    -- test_offline : request-JSON builder, image block order, base64, strict,
    --                tool_choice auto, no temperature, log stripping, error map.
    --                No HTTP call.
    -- test_live    : APEX session, preflight, ping (with no key configured this
    --                maps to BD-00201), an unauthenticated raw call to the API
    --                (TLS + ACL + real 401 mapping), and the logged request of a
    --                vision call has its base64 replaced.
    ----------------------------------------------------------------------------
    procedure test_offline;
    procedure test_live;
    procedure run_all;
end bd_test_llm;
/
