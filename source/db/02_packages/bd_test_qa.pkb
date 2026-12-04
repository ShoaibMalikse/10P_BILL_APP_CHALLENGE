create or replace package body bd_test_qa
as
    c_golden_tax constant varchar2(4000) :=
        'Taxes and duties total PKR 569.62 out of your current bill of PKR 3,430.24, or about 16.6%. '
        || 'The bill shows a split of 83.39% energy charges and 16.61% taxes. '
        || 'The tax lines are sales tax (PKR 520.21), electricity duty (PKR 29.41) and MUCT (KMC) (PKR 20.00).';
    c_golden_above constant varchar2(4000) :=
        'Two of the 12 previous months exceeded 200 units: July 2025 (239) and August 2025 (203). '
        || 'The current month used 151 units, so the count is two whether or not the current month is included.';

    ----------------------------------------------------------------------------
    function fnum(p_facts in clob, p_path in varchar2) return number is
    begin
        return json_value(p_facts, p_path returning number null on error);
    end fnum;

    function ftxt(p_facts in clob, p_path in varchar2) return varchar2 is
    begin
        return json_value(p_facts, p_path returning varchar2(4000) null on error);
    end ftxt;

    function is_json(p_c in clob) return boolean is
        l_o json_element_t;
    begin
        l_o := json_element_t.parse(p_c);
        return l_o is not null;
    exception
        when others then
            return false;
    end is_json;

    ----------------------------------------------------------------------------
    -- independent recomputation for one bill (plain SQL, no BD_ANALYTICS)
    ----------------------------------------------------------------------------
    procedure check_bill(p_bill_id in number, p_code in varchar2) is
        l_l1      clob;
        l_bp      date;
        l_src     varchar2(20);
        l_cu      number;
        l_cb      number;
        l_n       number;
        l_sum     number;
        l_avg     number;
        l_max     number;
        l_maxp    varchar2(400);
        l_ly      number;
        l_s       number;
        l_w       number;
        l_paid    number;
        l_cred    number;
        l_unp     number;
        l_psrc    varchar2(20);
        l_avg3    number;
        l_bavg    number;
        l_fpa     number;
        l_a       bd_qa.t_answer;
        l_pfx     varchar2(100) := p_code || ' ';
    begin
        select l1_json into l_l1 from bd_bill where bill_id = p_bill_id;
        l_bp := to_date(json_value(l_l1, '$.bill_month') || '-01', 'YYYY-MM-DD');
        l_cu := json_value(l_l1, '$.units_consumed' returning number);
        l_cb := json_value(l_l1, '$.current_bill' returning number);
        select case when count(case when source = 'bar-chart' then 1 end) > 0 then 'bar-chart' else 'table' end
          into l_src from bd_history where bill_id = p_bill_id;

        -- previous 12 months
        select count(units), sum(units), avg(units), max(units),
               sum(case when extract(month from period) in (6, 7, 8) then units end),
               sum(case when extract(month from period) in (12, 1, 2) then units end)
          into l_n, l_sum, l_avg, l_max, l_s, l_w
          from bd_history
         where bill_id = p_bill_id and source = l_src
           and period < l_bp and period >= add_months(l_bp, -12);
        select listagg(to_char(period, 'YYYY-MM'), ',') within group (order by period)
          into l_maxp
          from bd_history
         where bill_id = p_bill_id and source = l_src
           and period < l_bp and period >= add_months(l_bp, -12) and units = l_max;
        select max(units) into l_ly from bd_history
         where bill_id = p_bill_id and source = l_src and period = add_months(l_bp, -12);

        l_a := bd_qa.answer_canonical(p_bill_id, 'Q2');
        bd_test.assert_eq(l_pfx || 'Q2 max units', fnum(l_a.facts_json, '$.max_prev_units'), l_max);
        bd_test.assert_eq(l_pfx || 'Q2 max periods', ftxt(l_a.facts_json, '$.max_prev_periods'), l_maxp);
        bd_test.assert_eq(l_pfx || 'Q2 window months', fnum(l_a.facts_json, '$.stats_history.units_count'), l_n);

        l_a := bd_qa.answer_canonical(p_bill_id, 'Q5');
        bd_test.assert_eq(l_pfx || 'Q5 last-year units', fnum(l_a.facts_json, '$.last_year_units'), l_ly);
        bd_test.assert_eq(l_pfx || 'Q5 current units', fnum(l_a.facts_json, '$.current_units'), l_cu);
        bd_test.assert_eq(l_pfx || 'Q5 difference', fnum(l_a.facts_json, '$.difference'), l_cu - l_ly);

        l_a := bd_qa.answer_canonical(p_bill_id, 'Q6');
        bd_test.assert_eq(l_pfx || 'Q6 avg prev', fnum(l_a.facts_json, '$.avg_prev'), round(l_avg, 4));
        bd_test.assert_eq(l_pfx || 'Q6 count prev', fnum(l_a.facts_json, '$.count_prev'), l_n);
        bd_test.assert_eq(l_pfx || 'Q6 avg incl', fnum(l_a.facts_json, '$.avg_incl'),
                          round(case when l_cu is null then l_avg else (l_sum + l_cu) / (l_n + 1) end, 4));

        l_a := bd_qa.answer_canonical(p_bill_id, 'Q7');
        bd_test.assert_eq(l_pfx || 'Q7 summer total', fnum(l_a.facts_json, '$.summer_total'), l_s);
        bd_test.assert_eq(l_pfx || 'Q7 winter total', fnum(l_a.facts_json, '$.winter_total'), l_w);
        bd_test.assert_eq(l_pfx || 'Q7 diff total', fnum(l_a.facts_json, '$.diff_total'), l_s - l_w);

        -- payments
        select case when count(case when source = 'payment-panel' then 1 end) > 0 then 'payment-panel' else l_src end
          into l_psrc from bd_history where bill_id = p_bill_id;
        select count(case when bill_amount > 0 and nvl(payment_amount, 0) >= bill_amount - 1 then 1 end),
               count(case when bill_amount <= 0 then 1 end),
               count(case when bill_amount > 0 and nvl(payment_amount, 0) = 0 then 1 end)
          into l_paid, l_cred, l_unp
          from bd_history
         where bill_id = p_bill_id and source = l_psrc and bill_amount is not null;
        l_a := bd_qa.answer_canonical(p_bill_id, 'Q8');
        bd_test.assert_eq(l_pfx || 'Q8 source', ftxt(l_a.facts_json, '$.source'), l_psrc);
        bd_test.assert_eq(l_pfx || 'Q8 paid', fnum(l_a.facts_json, '$.paid'), l_paid);
        bd_test.assert_eq(l_pfx || 'Q8 credit', fnum(l_a.facts_json, '$.credit'), l_cred);
        bd_test.assert_eq(l_pfx || 'Q8 unpaid incl latest',
                          fnum(l_a.facts_json, '$.unpaid') + fnum(l_a.facts_json, '$.latest_unpaid'), l_unp);

        -- 3-month average (last 3 months with units, current month included when printed)
        select avg(units) into l_avg3
          from (select units from (select period, units from bd_history
                                    where bill_id = p_bill_id and source = l_src and period < l_bp and units is not null
                                   union all
                                   select l_bp, l_cu from dual where l_cu is not null)
                 order by period desc fetch first 3 rows only);
        l_a := bd_qa.answer_canonical(p_bill_id, 'Q10');
        bd_test.assert_eq(l_pfx || 'Q10 avg3', fnum(l_a.facts_json, '$.avg3'), round(l_avg3, 4));
        bd_test.assert_eq(l_pfx || 'Q10 is_estimate', l_a.is_estimate, 'Y');
        bd_test.assert_true(l_pfx || 'Q10 labelled Estimate', l_a.answer_text like 'Estimate:%');

        l_a := bd_qa.answer_canonical(p_bill_id, 'Q11');
        if l_psrc = 'payment-panel' then
            select avg(units) into l_avg
              from (select units from bd_history where bill_id = p_bill_id and source = l_src
                       and period <= l_bp and period >= add_months(l_bp, -12));
            bd_test.assert_eq(l_pfx || 'Q11 KE set-aside', fnum(l_a.facts_json, '$.monthly_set_aside'),
                              round(l_cb / l_cu * l_avg));
        else
            select avg(bill_amount) into l_bavg from bd_history
             where bill_id = p_bill_id and source = l_src and period < l_bp and period >= add_months(l_bp, -12);
            bd_test.assert_eq(l_pfx || 'Q11 avg bill', fnum(l_a.facts_json, '$.bill_avg'), round(l_bavg, 4));
            bd_test.assert_eq(l_pfx || 'Q11 set-aside', fnum(l_a.facts_json, '$.monthly_set_aside'), greatest(round(l_bavg), 0));
        end if;

        select sum(amount) into l_fpa from bd_charge_line where bill_id = p_bill_id and line_type = 'fpa';
        l_a := bd_qa.answer_canonical(p_bill_id, 'Q3');
        bd_test.assert_eq(l_pfx || 'Q3 fpa amount', fnum(l_a.facts_json, '$.fpa_amount'), l_fpa);

        for i in 1 .. 12 loop
            l_a := bd_qa.answer_canonical(p_bill_id, 'Q' || i);
            bd_test.assert_true(l_pfx || 'Q' || i || ' has text', length(l_a.answer_text) > 40);
            bd_test.assert_true(l_pfx || 'Q' || i || ' facts is JSON', is_json(l_a.facts_json));
            bd_test.assert_eq(l_pfx || 'Q' || i || ' estimate flag', l_a.is_estimate, case when i in (10, 11, 12) then 'Y' else 'N' end);
        end loop;
    end check_bill;

    ----------------------------------------------------------------------------
    procedure check_hand(p_code in varchar2, p_qid in varchar2, p_path in varchar2, p_expected in number) is
        l_id number := bd_fixture.bill_id_of(p_code);
    begin
        bd_test.assert_eq(p_code || ' hand ' || p_qid || ' ' || p_path,
                          fnum(bd_qa.answer_canonical(l_id, p_qid).facts_json, p_path), p_expected);
    end check_hand;

    procedure check_hand_txt(p_code in varchar2, p_qid in varchar2, p_path in varchar2, p_expected in varchar2) is
        l_id number := bd_fixture.bill_id_of(p_code);
    begin
        bd_test.assert_eq(p_code || ' hand ' || p_qid || ' ' || p_path,
                          ftxt(bd_qa.answer_canonical(l_id, p_qid).facts_json, p_path), p_expected);
    end check_hand_txt;

    ----------------------------------------------------------------------------
    procedure run is
        l_cnt pls_integer := 0;
        l_id  number;
    begin
        bd_test.reset;
        bd_test.suite('BD_QA canonical answers vs independent recomputation (training fixtures)');
        for b in (select bill_id, regexp_replace(bill_code, '^FX_', '') code
                    from bd_bill where bill_code like 'FX\_%' escape '\' order by bill_code)
        loop
            l_cnt := l_cnt + 1;
            check_bill(b.bill_id, b.code);
        end loop;
        bd_test.assert_eq('fixture bills loaded', l_cnt, 5);

        bd_test.suite('hand-checked values');
        check_hand('KESC_0008', 'Q2', '$.max_prev_units', 239);
        check_hand_txt('KESC_0008', 'Q2', '$.max_prev_periods', '2025-07');
        check_hand('KESC_0008', 'Q5', '$.last_year_units', 141);
        check_hand('KESC_0008', 'Q7', '$.summer_total', 639);
        check_hand('KESC_0008', 'Q7', '$.winter_total', 308);
        check_hand('KESC_0008', 'Q3', '$.units_x_rate', 125.27);
        check_hand('KESC_0008', 'Q4', '$.payable_after_max', 3716);
        check_hand('KESC_0008', 'Q8', '$.paid', 3);
        check_hand('KESC_0008', 'Q10', '$.forecast_units', 148);      -- 138 x 151/141
        check_hand('KESC_0004', 'Q10', '$.forecast_units', 609);      -- 637 x 901/943
        check_hand('IESCO_0004', 'Q10', '$.forecast_units', 105);     -- (110+47+158)/3, ratio 158/20 rejected
        check_hand('LESCO_0006', 'Q10', '$.forecast_units', 213);     -- (350+225+65)/3
        check_hand('LESCO_0005', 'Q10', '$.forecast_units', -836);    -- (-402-1955-152)/3
        check_hand('IESCO_0004', 'Q8', '$.unpaid', 1);                -- Jul26 566 paid 0
        check_hand('LESCO_0006', 'Q8', '$.unpaid', 5);
        check_hand('LESCO_0006', 'Q8', '$.latest_unpaid', 1);
        check_hand('LESCO_0005', 'Q8', '$.credit', 12);
        check_hand('IESCO_0004', 'Q11', '$.monthly_set_aside', 1916); -- 22991/12
        check_hand('KESC_0004', 'Q8', '$.partial', 1);
        check_hand_txt('KESC_0004', 'Q1', '$.net_metered', 'Y');
        check_hand_txt('LESCO_0005', 'Q1', '$.net_metered', 'Y');
        check_hand_txt('KESC_0008', 'Q1', '$.net_metered', 'N');
        check_hand_txt('IESCO_0004', 'Q1', '$.net_metered', 'N');
        check_hand_txt('LESCO_0006', 'Q1', '$.net_metered', 'N');

        bd_test.suite('golden answers (guide, KESC_0008)');
        l_id := bd_fixture.bill_id_of('KESC_0008');
        bd_test.assert_eq('golden TAX_SHARE text', bd_qa.answer_extra(l_id, 'TAX_SHARE').answer_text, c_golden_tax);
        bd_test.assert_eq('golden MONTHS_ABOVE text', bd_qa.answer_extra(l_id, 'MONTHS_ABOVE', 200).answer_text, c_golden_above);
        bd_test.assert_eq('golden MONTHS_ABOVE count', fnum(bd_qa.answer_extra(l_id, 'MONTHS_ABOVE', 200).facts_json, '$.count_history'), 2);

        bd_test.suite('persisted answers');
        select count(*) into l_cnt
          from bd_answer a join bd_bill b on b.bill_id = a.bill_id
         where b.bill_code like 'FX\_%' escape '\' and a.source = 'CANONICAL' and a.question_id is not null;
        bd_test.assert_eq('BD_ANSWER canonical rows for fixtures', l_cnt, 60);

        bd_test.summary;
    end run;

    ----------------------------------------------------------------------------
    procedure print_answers is
        l_a bd_qa.t_answer;
    begin
        for b in (select bill_id, regexp_replace(bill_code, '^FX_', '') code
                    from bd_bill where bill_code like 'FX\_%' escape '\' order by bill_code)
        loop
            dbms_output.put_line('==== ' || b.code);
            for i in 1 .. 12 loop
                l_a := bd_qa.answer_canonical(b.bill_id, 'Q' || i);
                dbms_output.put_line(b.code || ' Q' || i || case when l_a.is_estimate = 'Y' then ' [estimate]' end
                                     || ': ' || l_a.answer_text);
            end loop;
        end loop;
    end print_answers;

    procedure print_markdown is
        l_a bd_qa.t_answer;
    begin
        dbms_output.put_line('# Level 2 canonical answers on the training fixtures');
        dbms_output.put_line('');
        dbms_output.put_line('Generated by `BD_TEST_QA.print_markdown` (deterministic builders in `BD_QA`, no LLM) from the hand-checked');
        dbms_output.put_line('fixtures in `source/tests/fixtures/`, loaded as bills `FX_<code>` by `source/tests/load_fixtures.sql`.');
        for b in (select bill_id, regexp_replace(bill_code, '^FX_', '') code
                    from bd_bill where bill_code like 'FX\_%' escape '\' order by bill_code)
        loop
            dbms_output.put_line('');
            dbms_output.put_line('## ' || b.code);
            for i in 1 .. 12 loop
                l_a := bd_qa.answer_canonical(b.bill_id, 'Q' || i);
                dbms_output.put_line('');
                dbms_output.put_line('**Q' || i || '. ' || bd_qa.question_text('Q' || i) || '**');
                dbms_output.put_line('');
                dbms_output.put_line(l_a.answer_text);
                dbms_output.put_line('');
                dbms_output.put_line('_Method: ' || l_a.method_note || '_');
            end loop;
            if b.code = 'KESC_0008' then
                dbms_output.put_line('');
                dbms_output.put_line('**Guide sample: How much of my bill is taxes?**');
                dbms_output.put_line('');
                dbms_output.put_line(bd_qa.answer_extra(b.bill_id, 'TAX_SHARE').answer_text);
                dbms_output.put_line('');
                dbms_output.put_line('**Guide sample: How many months in my history went above 200 units?**');
                dbms_output.put_line('');
                dbms_output.put_line(bd_qa.answer_extra(b.bill_id, 'MONTHS_ABOVE', 200).answer_text);
            end if;
        end loop;
    end print_markdown;

    procedure run_all is
    begin
        run;
        print_answers;
    end run_all;

end bd_test_qa;
/
