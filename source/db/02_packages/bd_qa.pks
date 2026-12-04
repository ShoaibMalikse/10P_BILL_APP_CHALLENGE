create or replace package bd_qa
authid definer
as
    ----------------------------------------------------------------------------
    -- BD_QA  --  deterministic Level 2 answer builders (brief 3.3). No LLM calls.
    --
    -- Every number comes from BD_ANALYTICS / the stored bill rows. Each answer
    -- names its window and months, labels estimates "Estimate:" with the method,
    -- states the reading used for ambiguous questions, and says plainly when
    -- the bill does not show something.
    --
    -- Inputs read for a bill: BD_BILL.l1_json (scalar Level 1 values),
    -- BD_BILL.extract_json (record_bill shape: customer_type,
    -- net_metering_indicators[], percent_split{energy_pct,tax_pct},
    -- late_payment.not_to_be_paid), BD_CHARGE_LINE, BD_TAX_LINE, BD_HISTORY,
    -- BD_LATE_TIER, BD_FPA_REF, BD_METER_REGISTER.
    ----------------------------------------------------------------------------

    type t_answer is record (
        question_id  varchar2(20),
        answer_text  varchar2(32767),
        method_note  varchar2(4000),
        is_estimate  varchar2(1),            -- Y | N
        facts_json   clob                    -- every input number ("How we calculated this")
    );

    -- canonical question text for Q1..Q12
    function question_text(p_qid in varchar2) return varchar2;

    -- one canonical answer; p_qid 'Q1'..'Q12' (also '1'..'12').
    -- Raises BD-00502 for an unknown question id, BD-00503 for an unknown bill.
    function answer_canonical(p_bill_id in number, p_qid in varchar2) return t_answer;

    -- SQL-callable wrappers
    function answer_text(p_bill_id in number, p_qid in varchar2) return clob;
    function answer_facts(p_bill_id in number, p_qid in varchar2) return clob;

    -- builds Q1..Q12 and upserts them into BD_ANSWER (source CANONICAL, one row
    -- per bill and question; overwrites an earlier canonical/polished row).
    -- question text comes from BD_QUESTION_TEMPLATE for the bill_code when
    -- present, else question_text(). Does not commit.
    procedure answer_all(p_bill_id in number);

    -- extra builders for the guide's sample questions (brief 1.2):
    --   'TAX_SHARE'    "How much of my bill is taxes?"            (p_param ignored)
    --   'MONTHS_ABOVE' "How many months in my history went above N units?" (p_param = N, default 200)
    function answer_extra(p_bill_id in number, p_kind in varchar2, p_param in number default null) return t_answer;

end bd_qa;
/
