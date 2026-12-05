create or replace package body bd_qa
as
    subtype t_txt is varchar2(32767);
    type t_strs is table of varchar2(4000);

    type t_ctx is record (
        bill_id        number,
        bill_code      varchar2(100),
        provider       varchar2(10),
        hsrc           varchar2(20),
        bp             date,
        cur_units      number,
        current_bill   number,
        total_taxes    number,
        total_charges  number,
        pay_within     number,
        pay_after      number,
        arrears        number,
        due_date       date,
        ext            clob
    );

    ----------------------------------------------------------------------------
    -- formatting helpers
    ----------------------------------------------------------------------------
    function mn(p_d in date) return varchar2 is
    begin
        return bd_parse.month_name(p_d);
    end mn;

    function dmy(p_d in date) return varchar2 is
    begin
        return to_char(p_d, 'FMDD Month YYYY', 'NLS_DATE_LANGUAGE=ENGLISH');
    end dmy;

    function pkr(p_n in number, p_dec in pls_integer default null) return varchar2 is
    begin
        return bd_parse.fmt_pkr(p_n, p_dec);
    end pkr;

    -- units / plain numbers: whole numbers without decimals, else 2 decimals
    function u(p_n in number) return varchar2 is
    begin
        return bd_parse.fmt_num(p_n);
    end u;

    -- 1 decimal, dropped when it is .0
    function u1(p_n in number) return varchar2 is
        l_r number := round(p_n, 1);
    begin
        if l_r is null then
            return null;
        end if;
        return bd_parse.fmt_num(l_r, case when l_r = trunc(l_r) then 0 else 1 end);
    end u1;

    function signed1(p_n in number) return varchar2 is
    begin
        return case when p_n > 0 then '+' end || u1(p_n);
    end signed1;

    function word(p_n in number) return varchar2 is
    begin
        return case p_n
                   when 0 then 'zero' when 1 then 'one' when 2 then 'two' when 3 then 'three'
                   when 4 then 'four' when 5 then 'five' when 6 then 'six' when 7 then 'seven'
                   when 8 then 'eight' when 9 then 'nine' when 10 then 'ten' when 11 then 'eleven'
                   when 12 then 'twelve' when 13 then 'thirteen'
                   else u(p_n)
               end;
    end word;

    function cap(p_s in varchar2) return varchar2 is
    begin
        return upper(substr(p_s, 1, 1)) || substr(p_s, 2);
    end cap;

    function join_list(p_items in t_strs, p_last in varchar2 default ' and ', p_sep in varchar2 default null) return varchar2 is
        l_t   t_txt;
        l_sep varchar2(10) := coalesce(p_sep, case when p_last = '; ' then '; ' else ', ' end);
    begin
        for i in 1 .. p_items.count loop
            l_t := l_t || case when i = 1 then null
                               when i = p_items.count then p_last
                               else l_sep end || p_items(i);
        end loop;
        return l_t;
    end join_list;

    -- 'July 2025 (239), August 2025 (203)'; current month marked
    function month_units(p_m in bd_analytics.t_months) return varchar2 is
        l_items t_strs := t_strs();
    begin
        for i in 1 .. p_m.count loop
            l_items.extend;
            l_items(l_items.count) := mn(p_m(i).period) || ' ('
                || coalesce(u(p_m(i).units), 'not printed')
                || case when p_m(i).is_current = 'Y' then ', this bill' end || ')';
        end loop;
        return join_list(l_items);
    end month_units;

    -- '2025-07,2025-08' -> 'July 2025 and August 2025'
    function period_names(p_list in varchar2) return varchar2 is
        l_items t_strs := t_strs();
        l_tok   varchar2(20);
        i       pls_integer := 1;
    begin
        loop
            l_tok := regexp_substr(p_list, '[^,]+', 1, i);
            exit when l_tok is null;
            l_items.extend;
            l_items(l_items.count) := mn(bd_parse.to_period(l_tok));
            i := i + 1;
        end loop;
        return join_list(l_items);
    end period_names;

    function period_count(p_list in varchar2) return pls_integer is
    begin
        return case when p_list is null then 0 else regexp_count(p_list, ',') + 1 end;
    end period_count;

    function pct_of(p_part in number, p_whole in number) return number is
    begin
        if p_whole is null or p_whole = 0 or p_part is null then
            return null;
        end if;
        return p_part / p_whole * 100;
    end pct_of;

    ----------------------------------------------------------------------------
    -- JSON helpers
    ----------------------------------------------------------------------------
    procedure pn(p_o in out nocopy json_object_t, p_key in varchar2, p_n in number) is
    begin
        if p_n is null then p_o.put_null(p_key); else p_o.put(p_key, p_n); end if;
    end pn;

    procedure ps(p_o in out nocopy json_object_t, p_key in varchar2, p_s in varchar2) is
    begin
        if p_s is null then p_o.put_null(p_key); else p_o.put(p_key, p_s); end if;
    end ps;

    procedure pj(p_o in out nocopy json_object_t, p_key in varchar2, p_json in clob) is
    begin
        if p_json is null then
            p_o.put_null(p_key);
        elsif ltrim(dbms_lob.substr(p_json, 1, 1)) = '[' then
            p_o.put(p_key, json_array_t.parse(p_json));
        else
            p_o.put(p_key, json_object_t.parse(p_json));
        end if;
    end pj;

    ----------------------------------------------------------------------------
    -- context
    ----------------------------------------------------------------------------
    function load_ctx(p_bill_id in number) return t_ctx is
        l_c  t_ctx;
        l_l1 clob;
    begin
        begin
            select bill_id, bill_code, coalesce(provider, provider_hint), l1_json, extract_json
              into l_c.bill_id, l_c.bill_code, l_c.provider, l_l1, l_c.ext
              from bd_bill where bill_id = p_bill_id;
        exception
            when no_data_found then
                bd_core.raise_bd('BD-00503', 'bill ' || p_bill_id || ' not found');
        end;
        l_c.provider      := coalesce(l_c.provider, json_value(l_l1, '$.provider'));
        l_c.hsrc          := bd_analytics.usage_source(p_bill_id);
        l_c.bp            := bd_analytics.bill_period(p_bill_id);
        l_c.cur_units     := bd_analytics.current_units(p_bill_id);
        l_c.current_bill  := json_value(l_l1, '$.current_bill'            returning number null on error);
        l_c.total_taxes   := json_value(l_l1, '$.total_taxes'             returning number null on error);
        l_c.total_charges := json_value(l_l1, '$.total_charges'           returning number null on error);
        l_c.pay_within    := json_value(l_l1, '$.payable_within_due_date' returning number null on error);
        l_c.pay_after     := json_value(l_l1, '$.payable_after_due_date'  returning number null on error);
        l_c.arrears       := json_value(l_l1, '$.arrears'                 returning number null on error);
        l_c.due_date      := bd_parse.to_date_any(json_value(l_l1, '$.due_date'));
        return l_c;
    end load_ctx;

    function ext_text(p_c in t_ctx, p_path in varchar2) return varchar2 is
    begin
        return json_value(p_c.ext, p_path returning varchar2(4000) null on error);
    end ext_text;

    function ext_num(p_c in t_ctx, p_path in varchar2) return number is
    begin
        return json_value(p_c.ext, p_path returning number null on error);
    end ext_num;

    -- units of a usage month anywhere in the printed history (current month: printed units)
    function hist_units(p_c in t_ctx, p_period in date) return number is
        l_u number;
    begin
        if p_period = p_c.bp and p_c.cur_units is not null then
            return p_c.cur_units;
        end if;
        select max(units) into l_u from bd_history
         where bill_id = p_c.bill_id and source = p_c.hsrc and period = p_period;
        return l_u;
    end hist_units;

    -- phrase for the PREV window
    function window_desc(p_c in t_ctx, p_m in bd_analytics.t_months) return varchar2 is
        l_total pls_integer;
    begin
        if p_m.count = 0 then
            return 'the history (no months printed)';
        end if;
        if p_c.hsrc = 'bar-chart' then
            select count(*) into l_total from bd_history where bill_id = p_c.bill_id and source = 'bar-chart';
            return 'the ' || u(p_m.count) || ' months before this bill on the ' || u(l_total) || '-month usage chart ('
                   || mn(p_m(1).period) || ' to ' || mn(p_m(p_m.count).period) || ')';
        end if;
        return 'the ' || u(p_m.count) || '-month bill history (' || mn(p_m(1).period) || ' to '
               || mn(p_m(p_m.count).period) || ', which does not include the current month)';
    end window_desc;

    function net_note(p_neg in pls_integer) return varchar2 is
    begin
        if nvl(p_neg, 0) = 0 then
            return null;
        end if;
        return ' This is a net-metered connection, so the history shows net units: a negative month means more '
               || 'electricity was exported to the grid than was used.';
    end net_note;

    function new_answer(p_qid in varchar2) return t_answer is
        l_a t_answer;
    begin
        l_a.question_id := p_qid;
        l_a.is_estimate := 'N';
        return l_a;
    end new_answer;

    ----------------------------------------------------------------------------
    -- Q1 net metering
    ----------------------------------------------------------------------------
    function q1(p_c in t_ctx) return t_answer is
        l_a      t_answer := new_answer('Q1');
        l_f      json_object_t := json_object_t();
        l_ind    t_strs := t_strs();
        l_std    t_strs := t_strs();
        l_ctype  varchar2(30) := ext_text(p_c, '$.customer_type');
        l_regs   pls_integer;
        l_ie     pls_integer;
        l_nmb    number;
        l_neg    pls_integer;
        l_hcnt   pls_integer;
        l_ntbp   varchar2(10) := ext_text(p_c, '$.late_payment.not_to_be_paid');
        l_net    boolean;
        l_t      t_txt;
        l_arr    json_array_t := json_array_t();
    begin
        for r in (select jt.txt
                    from json_table(p_c.ext, '$.net_metering_indicators[*]'
                                    columns (txt varchar2(4000) path '$')) jt
                   where jt.txt is not null)
        loop
            l_ind.extend;
            l_ind(l_ind.count) := rtrim(r.txt, '. ');
            l_arr.append(r.txt);
        end loop;

        select count(*),
               count(case when lower(register_name) like '%import%' or lower(register_name) like '%export%' then 1 end)
          into l_regs, l_ie
          from bd_meter_register where bill_id = p_c.bill_id;
        select sum(amount) into l_nmb
          from bd_charge_line
         where bill_id = p_c.bill_id and lower(printed_label) like '%net metering%';
        select count(units), count(case when units < 0 then 1 end)
          into l_hcnt, l_neg
          from bd_history where bill_id = p_c.bill_id and source = p_c.hsrc;

        l_net := l_ind.count > 0 or upper(l_ctype) = 'NM' or l_ie > 0 or l_nmb is not null or l_neg > 0
                 or l_ntbp = 'true';

        if l_net then
            if l_ind.count = 0 then
                if upper(l_ctype) = 'NM' then l_ind.extend; l_ind(l_ind.count) := 'Customer Type NM'; end if;
                if l_ie > 0 then l_ind.extend; l_ind(l_ind.count) := 'import/export meter registers'; end if;
                if l_nmb is not null then l_ind.extend; l_ind(l_ind.count) := 'a Net Metering Benefit line of ' || pkr(l_nmb); end if;
                if l_ntbp = 'true' then l_ind.extend; l_ind(l_ind.count) := 'the after-due-date amount is printed "NOT TO BE PAID"'; end if;
            end if;
            l_t := 'This is a net-metered (solar) connection. The bill shows: ' || join_list(l_ind, '; ') || '.';
            if l_neg > 0 then
                l_t := l_t || ' In the usage history, ' || word(l_neg) || ' of the ' || u(l_hcnt)
                       || ' months have negative units, meaning more electricity was exported to the grid than used.';
            elsif l_nmb is not null and instr(l_t, 'Net Metering Benefit') = 0 then
                l_t := l_t || ' This month''s Net Metering Benefit is ' || pkr(l_nmb) || '.';
            end if;
        else
            if l_regs = 1 then
                for r in (select previous_reading, current_reading, units from bd_meter_register
                           where bill_id = p_c.bill_id)
                loop
                    l_std.extend;
                    l_std(l_std.count) := 'the meter has a single energy register ('
                        || case when r.previous_reading is not null then 'previous reading ' || u(r.previous_reading)
                                || ', current ' || u(r.current_reading) || ', ' end
                        || u(r.units) || ' units)';
                end loop;
            elsif l_regs > 1 then
                l_std.extend;
                l_std(l_std.count) := 'the meter has ' || word(l_regs) || ' registers, none of them an import/export register';
            end if;
            l_std.extend;
            l_std(l_std.count) := 'there is no import/export register, no "Net Metering Benefit" line and no net-metering label';
            if l_ctype is not null then
                l_std.extend;
                l_std(l_std.count) := 'the customer type is printed as ' || l_ctype;
            end if;
            if l_hcnt > 0 then
                l_std.extend;
                l_std(l_std.count) := 'all ' || u(l_hcnt) || ' months of usage history show positive units';
            end if;
            l_t := 'This is a standard connection, not net-metered. How we can tell: ' || join_list(l_std, '; ') || '.';
        end if;

        l_f.put('net_metered', case when l_net then 'Y' else 'N' end);
        l_f.put('printed_indicators', l_arr);
        ps(l_f, 'customer_type', l_ctype);
        pn(l_f, 'register_count', l_regs);
        pn(l_f, 'import_export_registers', l_ie);
        pn(l_f, 'net_metering_benefit', l_nmb);
        pn(l_f, 'history_months', l_hcnt);
        pn(l_f, 'negative_history_months', l_neg);
        l_f.put('not_to_be_paid', nvl(l_ntbp, 'false'));
        l_a.answer_text := l_t;
        l_a.method_note := 'Checked the printed net-metering signs: customer type NM, import/export registers, Net Metering Benefit line, '
                           || '"NET METERING CONNECTION"/"NOT TO BE PAID" text, CR amounts and negative history units.';
        l_a.facts_json  := l_f.to_clob;
        return l_a;
    end q1;

    ----------------------------------------------------------------------------
    -- Q2 highest month
    ----------------------------------------------------------------------------
    function q2(p_c in t_ctx) return t_answer is
        l_a  t_answer := new_answer('Q2');
        l_f  json_object_t := json_object_t();
        l_p  bd_analytics.t_months := bd_analytics.history_window(p_c.bill_id, 'N');
        l_i  bd_analytics.t_months := bd_analytics.history_window(p_c.bill_id, 'Y');
        l_sp bd_analytics.t_stats := bd_analytics.stats(l_p);
        l_si bd_analytics.t_stats := bd_analytics.stats(l_i);
        l_t  t_txt;
        l_cu number := p_c.cur_units;
    begin
        if l_sp.units_cnt = 0 then
            l_t := 'The bill does not print a usage history, so the highest month in the last 12 months cannot be found.';
        else
            l_t := 'In ' || window_desc(p_c, l_p) || ', the highest consumption was '
                || case when period_count(l_sp.max_periods) = 1
                        then period_names(l_sp.max_periods) || ', with ' || u(l_sp.max_units) || ' units'
                        else 'a tie between ' || period_names(l_sp.max_periods) || ', at ' || u(l_sp.max_units) || ' units each'
                   end || '.';
            if l_cu is null then
                l_t := l_t || ' This bill does not print a single units figure for the current month (' || mn(p_c.bp)
                           || '), so it could not be included.';
            elsif l_cu > l_sp.max_units then
                l_t := l_t || ' If you include the current month, ' || mn(p_c.bp) || ' is higher still, at ' || u(l_cu)
                           || ' units: so the answer is ' || period_names(l_sp.max_periods) || ' for the history months alone, and '
                           || mn(p_c.bp) || ' with the current month included.';
            elsif l_cu = l_sp.max_units then
                l_t := l_t || ' The current month (' || mn(p_c.bp) || ') also used ' || u(l_cu)
                           || ' units, so it ties for the highest if you include it.';
            else
                l_t := l_t || ' The current month (' || mn(p_c.bp) || ', ' || u(l_cu)
                           || ' units) is lower, so the answer is the same whether or not it is included.';
            end if;
            if l_sp.negative_cnt > 0 then
                l_t := l_t || net_note(l_sp.negative_cnt) || ' Here "highest" means the highest net use.';
            end if;
        end if;
        pj(l_f, 'window_history', bd_analytics.months_json(l_p));
        pj(l_f, 'stats_history', bd_analytics.stats_json(l_sp));
        pj(l_f, 'stats_with_current', bd_analytics.stats_json(l_si));
        pn(l_f, 'max_prev_units', l_sp.max_units);
        ps(l_f, 'max_prev_periods', l_sp.max_periods);
        pn(l_f, 'max_incl_units', l_si.max_units);
        ps(l_f, 'max_incl_periods', l_si.max_periods);
        pn(l_f, 'current_units', l_cu);
        ps(l_f, 'bill_period', bd_parse.period_to_text(p_c.bp));
        l_a.answer_text := l_t;
        l_a.method_note := 'Maximum of the printed history units before the bill month, then compared with the current month''s units; ties listed.';
        l_a.facts_json  := l_f.to_clob;
        return l_a;
    end q2;

    ----------------------------------------------------------------------------
    -- Q3 FPA / FCA
    ----------------------------------------------------------------------------
    function q3(p_c in t_ctx) return t_answer is
        l_a      t_answer := new_answer('Q3');
        l_f      json_object_t := json_object_t();
        l_amt    number;
        l_label  varchar2(400);
        l_ref    date;
        l_units  number;
        l_rate   number;
        l_ramt   number;
        l_src    varchar2(4000);
        l_hu     number;
        l_lag    number;
        l_t      t_txt;
        l_kind   varchar2(100);
        l_taxes  t_strs := t_strs();
        l_tsum   number;
    begin
        select sum(amount), max(printed_label) keep (dense_rank first order by seq)
          into l_amt, l_label
          from bd_charge_line
         where bill_id = p_c.bill_id and line_type = 'fpa' and include_in_l1 = 'Y';
        for r in (select ref_period, units, rate, amount, coalesce(source_text_translated, source_text) src
                    from bd_fpa_ref where bill_id = p_c.bill_id order by seq fetch first 1 row only)
        loop
            l_ref := r.ref_period; l_units := r.units; l_rate := r.rate; l_ramt := r.amount; l_src := r.src;
        end loop;
        for r in (select printed_label, amount from bd_tax_line
                   where bill_id = p_c.bill_id and upper(printed_label) like '%FPA%' order by seq)
        loop
            l_taxes.extend;
            l_taxes(l_taxes.count) := r.printed_label || ' (' || pkr(r.amount) || ')';
            l_tsum := nvl(l_tsum, 0) + r.amount;
        end loop;

        l_amt  := coalesce(l_amt, l_ramt);
        l_kind := case when upper(l_label) like 'FCA%' or p_c.provider = 'KE'
                       then 'fuel charge adjustment (FCA)' else 'fuel price adjustment (FPA)' end;

        if l_amt is null then
            l_t := 'This bill does not show any fuel adjustment: there is no FPA or FCA line in the charges and no FPA reference note, '
                || 'so no fuel adjustment is being charged on this bill as printed.';
        else
            l_t := 'You are being charged ' || pkr(l_amt) || ' as ' || l_kind
                || case when l_label is not null then ', printed as "' || l_label || '"' end || '.';
            if l_ref is not null then
                l_t := l_t || ' It is for ' || mn(l_ref) || ' consumption';
                if l_units is not null and l_rate is not null then
                    l_t := l_t || ': ' || u(l_units) || ' units x PKR ' || to_char(l_rate, 'FM990.0999', 'NLS_NUMERIC_CHARACTERS=''.,''')
                               || ' per unit = ' || pkr(round(l_units * l_rate, 2)) || '.';
                elsif l_units = 0 then
                    -- a printed 0 units: no per-unit rate can be worked out
                    l_t := l_t || ': the fuel adjustment note shows 0 units for that month, so no per-unit rate can be worked out.';
                elsif l_units is not null then
                    l_t := l_t || ': ' || pkr(nvl(l_ramt, l_amt)) || ' on ' || u(l_units) || ' units (about PKR '
                               || bd_parse.fmt_num(nvl(l_ramt, l_amt) / l_units, 2) || ' per unit, worked out from those two figures)'
                               || case when lower(l_src) like '%urdu%' then ', as stated in the bill''s Urdu note (translated)' end || '.';
                else
                    l_t := l_t || '.';
                end if;
                l_hu := hist_units(p_c, l_ref);
                if l_units is not null and l_hu is not null and abs(l_hu - l_units) < 1 then
                    l_t := l_t || ' That matches the ' || u(l_hu) || ' units shown for ' || mn(l_ref) || ' in your usage history.';
                end if;
                if p_c.bp is not null then
                    l_lag := months_between(p_c.bp, l_ref);
                    if l_lag > 0 then
                        l_t := l_t || ' That is ' || word(l_lag) || ' month' || case when l_lag > 1 then 's' end || ' before the '
                                   || mn(p_c.bp) || ' bill month: fuel adjustments are charged later, once the actual fuel cost for that month is known.';
                    end if;
                end if;
            else
                l_t := l_t || ' The bill does not print which month the adjustment relates to.';
            end if;
            if l_taxes.count > 0 then
                l_t := l_t || ' Taxes on the FPA are printed separately: ' || join_list(l_taxes) || ', so the total fuel-related amount is '
                           || pkr(l_amt + l_tsum) || '.';
            end if;
            if p_c.provider <> 'KE' and p_c.current_bill is not null and p_c.pay_within is not null then
                l_t := l_t || ' On this bill format the Total FPA is added on top of the Current Bill of ' || pkr(p_c.current_bill)
                           || ', and is part of the ' || pkr(p_c.pay_within) || ' payable within the due date.';
            end if;
        end if;
        pn(l_f, 'fpa_amount', l_amt);
        ps(l_f, 'fpa_label', l_label);
        ps(l_f, 'ref_period', bd_parse.period_to_text(l_ref));
        pn(l_f, 'ref_units', l_units);
        pn(l_f, 'ref_rate', l_rate);
        pn(l_f, 'ref_amount', l_ramt);
        pn(l_f, 'units_x_rate', case when l_units is not null and l_rate is not null then round(l_units * l_rate, 2) end);
        pn(l_f, 'history_units_ref_month', l_hu);
        pn(l_f, 'lag_months', l_lag);
        pn(l_f, 'fpa_tax_total', l_tsum);
        ps(l_f, 'source_text', l_src);
        l_a.answer_text := l_t;
        l_a.method_note := 'Sum of the printed FPA/FCA charge lines; reference month, units and rate from the printed FPA/FCA label or note.';
        l_a.facts_json  := l_f.to_clob;
        return l_a;
    end q3;

    ----------------------------------------------------------------------------
    -- Q4 late payment
    ----------------------------------------------------------------------------
    function q4(p_c in t_ctx) return t_answer is
        l_a     t_answer := new_answer('Q4');
        l_f     json_object_t := json_object_t();
        l_arr   json_array_t := json_array_t();
        l_o     json_object_t;
        l_items t_strs := t_strs();
        l_cnt   pls_integer := 0;
        l_maxs  number;
        l_maxp  number;
        l_ntbp  boolean := ext_text(p_c, '$.late_payment.not_to_be_paid') = 'true';
        l_t     t_txt;
        l_win   varchar2(400);
    begin
        for r in (select tier_label, surcharge_pct, surcharge_amount, payable_amount, date_text
                    from bd_late_tier where bill_id = p_c.bill_id order by seq)
        loop
            l_cnt  := l_cnt + 1;
            l_maxs := greatest(nvl(l_maxs, 0), nvl(abs(r.surcharge_amount), 0));
            if r.payable_amount is not null then
                l_maxp := greatest(nvl(l_maxp, r.payable_amount), r.payable_amount);
            end if;
            if upper(r.tier_label || r.date_text) like '%NOT TO BE PAID%' then
                l_ntbp := true;
            end if;
            l_items.extend;
            l_items(l_items.count) := '(' || l_cnt || ') ' || r.tier_label || ': '
                || coalesce(pkr(r.surcharge_amount), 'no amount printed')
                || case when r.payable_amount is not null then ', making the total ' || pkr(r.payable_amount) end
                || case when r.date_text is not null then ' ("' || r.date_text || '")' end;
            l_o := json_object_t();
            ps(l_o, 'label', r.tier_label);
            pn(l_o, 'pct', r.surcharge_pct);
            pn(l_o, 'surcharge', r.surcharge_amount);
            pn(l_o, 'payable', r.payable_amount);
            ps(l_o, 'window', r.date_text);
            l_arr.append(l_o);
        end loop;

        if l_cnt = 0 then
            l_t := 'This bill does not print any late payment surcharge.'
                || case when p_c.pay_after is not null then ' It shows an amount payable after the due date of ' || pkr(p_c.pay_after)
                        || case when p_c.pay_within is not null then ', compared with ' || pkr(p_c.pay_within) || ' within the due date' end
                        || ', a difference of ' || pkr(p_c.pay_after - nvl(p_c.pay_within, 0)) || '.' end;
        elsif nvl(l_maxs, 0) = 0 and (p_c.pay_within is null or p_c.pay_within <= 0
                                       or nvl(l_maxp, p_c.pay_within) <= p_c.pay_within) then
            select listagg(date_text, '; ') within group (order by seq) into l_win
              from bd_late_tier where bill_id = p_c.bill_id and date_text is not null;
            l_t := 'No late payment surcharge applies to this bill. The amount payable within the due date is '
                || coalesce(pkr(p_c.pay_within), 'not printed')
                || case when p_c.pay_within < 0 then ', which is a credit' when p_c.pay_within = 0 then ', so there is nothing to pay' end
                || case when l_ntbp then ', the after-due-date cells are printed "NOT TO BE PAID"'
                        else ', and the after-due-date amounts are printed as ' || coalesce(pkr(l_maxp), 'blank') end
                || case when l_maxs = 0 and l_ntbp then ' and the L.P surcharge is printed as 0' end
                || case when l_win is not null then ' (' || l_win || ')' end || '.';
            if p_c.arrears < 0 then
                l_t := l_t || ' Your account is in credit (previous dues/arrears ' || pkr(p_c.arrears) || ').';
            end if;
        else
            l_t := 'If you pay after the due date'
                || case when p_c.due_date is not null then ' (' || dmy(p_c.due_date) || ')' end
                || ', the bill adds a late payment surcharge'
                || case when l_cnt > 1 then ' in ' || word(l_cnt) || ' steps' end || ': ' || join_list(l_items, '; ') || '.';
            if p_c.pay_within is not null and l_maxp is not null then
                l_t := l_t || ' Paid on time the amount is ' || pkr(p_c.pay_within) || ', so paying in the last window costs '
                           || pkr(l_maxp - p_c.pay_within) || ' more.';
            end if;
        end if;
        l_f.put('tiers', l_arr);
        pn(l_f, 'payable_within', p_c.pay_within);
        pn(l_f, 'payable_after_max', l_maxp);
        pn(l_f, 'extra_if_late', case when l_maxp is not null and p_c.pay_within is not null then l_maxp - p_c.pay_within end);
        ps(l_f, 'due_date', bd_parse.date_to_text(p_c.due_date));
        l_f.put('not_to_be_paid', case when l_ntbp then 'true' else 'false' end);
        l_a.answer_text := l_t;
        l_a.method_note := 'Late payment tiers exactly as printed (surcharge, payable amount, date window); extra cost = highest payable minus payable within due date.';
        l_a.facts_json  := l_f.to_clob;
        return l_a;
    end q4;

    ----------------------------------------------------------------------------
    -- Q5 same month last year
    ----------------------------------------------------------------------------
    function q5(p_c in t_ctx) return t_answer is
        l_a   t_answer := new_answer('Q5');
        l_f   json_object_t := json_object_t();
        l_ly  bd_analytics.t_month := bd_analytics.same_month_last_year(p_c.bill_id);
        l_cu  number := p_c.cur_units;
        l_d   number;
        l_pct number;
        l_t   t_txt;
        l_lyp date := add_months(p_c.bp, -12);
    begin
        if l_cu is null then
            l_t := 'This bill does not print a single units figure for ' || mn(p_c.bp)
                || ' (the meter has several registers and no billed-units total), so this month cannot be compared with last year.'
                || case when l_ly.units is not null then ' For reference, ' || mn(l_lyp) || ' shows ' || u(l_ly.units) || ' units in the history.' end;
        elsif l_ly.period is null or l_ly.units is null then
            l_t := 'The bill''s usage history does not include ' || mn(l_lyp) || ', so a same-month comparison with last year is not possible. '
                || 'This month (' || mn(p_c.bp) || ') you used ' || u(l_cu) || ' units.';
        else
            l_d   := l_cu - l_ly.units;
            l_pct := case when l_ly.units > 0 then pct_of(l_d, l_ly.units) end;
            l_t := case when l_d > 0 then 'Yes. ' when l_d < 0 then 'No. ' else 'No, it is the same. ' end
                || 'This month (' || mn(p_c.bp) || ') you used ' || u(l_cu) || ' units, compared with ' || u(l_ly.units)
                || ' units in ' || mn(l_lyp) || ', the same month last year. '
                || case when l_d = 0 then 'That is no change.'
                        else 'That is ' || u(abs(l_d)) || ' units ' || case when l_d > 0 then 'more' else 'fewer' end
                             || case when l_pct is not null then ' (' || signed1(l_pct) || '%)' end || '.' end;
            if l_ly.units < 0 or l_cu < 0 then
                l_t := l_t || net_note(1);
            end if;
        end if;
        ps(l_f, 'current_period', bd_parse.period_to_text(p_c.bp));
        pn(l_f, 'current_units', l_cu);
        ps(l_f, 'last_year_period', bd_parse.period_to_text(l_lyp));
        pn(l_f, 'last_year_units', l_ly.units);
        pn(l_f, 'difference', l_d);
        pn(l_f, 'pct_change', round(l_pct, 4));
        l_a.answer_text := l_t;
        l_a.method_note := 'Current units compared with the history month exactly 12 months before the bill month.';
        l_a.facts_json  := l_f.to_clob;
        return l_a;
    end q5;

    ----------------------------------------------------------------------------
    -- Q6 average
    ----------------------------------------------------------------------------
    function q6(p_c in t_ctx) return t_answer is
        l_a   t_answer := new_answer('Q6');
        l_f   json_object_t := json_object_t();
        l_p   bd_analytics.t_months := bd_analytics.history_window(p_c.bill_id, 'N');
        l_i   bd_analytics.t_months := bd_analytics.history_window(p_c.bill_id, 'Y');
        l_sp  bd_analytics.t_stats := bd_analytics.stats(l_p);
        l_si  bd_analytics.t_stats := bd_analytics.stats(l_i);
        l_cu  number := p_c.cur_units;
        l_d   number;
        l_pct number;
        l_t   t_txt;
    begin
        if l_sp.units_cnt = 0 then
            l_t := 'The bill does not print a usage history, so an average cannot be worked out.';
        else
            l_t := 'Over ' || window_desc(p_c, l_p) || ', you used ' || u(l_sp.sum_units) || ' units in '
                || u(l_sp.units_cnt) || ' months, an average of ' || u1(l_sp.avg_units) || ' units a month.';
            if l_sp.units_cnt < l_sp.month_cnt then
                l_t := l_t || ' (' || u(l_sp.month_cnt - l_sp.units_cnt) || ' month(s) have no readable units and were left out.)';
            end if;
            if l_cu is not null then
                l_d   := l_cu - l_sp.avg_units;
                l_pct := case when l_sp.avg_units > 0 then pct_of(l_d, l_sp.avg_units) end;
                l_t := l_t || ' This month (' || mn(p_c.bp) || ') you used ' || u(l_cu) || ' units, '
                    || case when round(l_d, 1) = 0 then 'right at that average'
                            else u1(abs(l_d)) || ' units ' || case when l_d > 0 then 'above' else 'below' end || ' the average'
                                 || case when l_pct is not null then ' (' || signed1(l_pct) || '%)' end end || '.';
                l_t := l_t || ' Including the current month, the ' || u(l_si.units_cnt) || '-month average is '
                    || u1(l_si.avg_units) || ' units.';
            else
                l_t := l_t || ' This bill does not print a units figure for the current month (' || mn(p_c.bp)
                    || '), so it cannot be compared with the average.';
            end if;
            l_t := l_t || net_note(l_sp.negative_cnt);
        end if;
        pj(l_f, 'stats_history', bd_analytics.stats_json(l_sp));
        pj(l_f, 'stats_with_current', bd_analytics.stats_json(l_si));
        pn(l_f, 'avg_prev', round(l_sp.avg_units, 4));
        pn(l_f, 'count_prev', l_sp.units_cnt);
        pn(l_f, 'sum_prev', l_sp.sum_units);
        pn(l_f, 'avg_incl', round(l_si.avg_units, 4));
        pn(l_f, 'count_incl', l_si.units_cnt);
        pn(l_f, 'current_units', l_cu);
        pn(l_f, 'diff_vs_avg_prev', round(l_d, 4));
        pn(l_f, 'pct_vs_avg_prev', round(l_pct, 4));
        l_a.answer_text := l_t;
        l_a.method_note := 'Mean of the printed history units before the bill month; the current month compared with it; the mean including the current month also given.';
        l_a.facts_json  := l_f.to_clob;
        return l_a;
    end q6;

    ----------------------------------------------------------------------------
    -- Q7 summer vs winter
    ----------------------------------------------------------------------------
    function q7(p_c in t_ctx) return t_answer is
        l_a   t_answer := new_answer('Q7');
        l_f   json_object_t := json_object_t();
        l_p   bd_analytics.t_months := bd_analytics.history_window(p_c.bill_id, 'N');
        l_su  bd_analytics.t_months := bd_analytics.season(l_p, 'SUMMER');
        l_wi  bd_analytics.t_months := bd_analytics.season(l_p, 'WINTER');
        l_ss  bd_analytics.t_stats := bd_analytics.stats(l_su);
        l_sw  bd_analytics.t_stats := bd_analytics.stats(l_wi);
        l_dt  number;
        l_da  number;
        l_t   t_txt;
        l_cu  number := p_c.cur_units;
        l_mm  pls_integer := extract(month from p_c.bp);
    begin
        if l_ss.units_cnt = 0 or l_sw.units_cnt = 0 then
            l_t := 'The printed history (' || window_desc(p_c, l_p) || ') does not include '
                || case when l_ss.units_cnt = 0 and l_sw.units_cnt = 0 then 'any summer (June to August) or winter (December to February) month'
                        when l_ss.units_cnt = 0 then 'any summer (June to August) month'
                        else 'any winter (December to February) month' end
                || ', so summer and winter cannot be compared from this bill.';
        else
            l_dt := l_ss.sum_units - l_sw.sum_units;
            l_da := l_ss.avg_units - l_sw.avg_units;
            l_t := 'Using ' || window_desc(p_c, l_p) || ': the summer months (June to August) were ' || month_units(l_su)
                || ', a total of ' || u(l_ss.sum_units) || ' units or ' || u1(l_ss.avg_units) || ' a month. The winter months (December to February) were '
                || month_units(l_wi) || ', a total of ' || u(l_sw.sum_units) || ' units or ' || u1(l_sw.avg_units) || ' a month.';
            if l_ss.units_cnt = l_sw.units_cnt then
                l_t := l_t || ' So you use ' || u(abs(l_dt)) || ' more units in '
                    || case when l_dt >= 0 then 'summer than in winter' else 'winter than in summer' end
                    || ', about ' || u1(abs(l_da)) || ' more per month'
                    || case when l_ss.avg_units > 0 and l_sw.avg_units > 0 and l_dt > 0
                            then ' (summer is about ' || u1(l_ss.avg_units / l_sw.avg_units) || ' times the winter level)' end || '.';
            else
                l_t := l_t || ' The window has ' || word(l_ss.units_cnt) || ' summer and ' || word(l_sw.units_cnt)
                    || ' winter months, so compare the monthly averages: summer is ' || u1(abs(l_da)) || ' units a month '
                    || case when l_da >= 0 then 'higher' else 'lower' end || ' (' || u(abs(l_dt)) || ' units difference in the totals).';
            end if;
            if l_cu is not null and ((l_mm in (6, 7, 8)) or (l_mm in (12, 1, 2))) then
                l_t := l_t || ' This month (' || mn(p_c.bp) || ', ' || u(l_cu) || ' units) is also a '
                    || case when l_mm in (6, 7, 8) then 'summer' else 'winter' end
                    || ' month but is not part of the 12-month history window; including it, the '
                    || case when l_mm in (6, 7, 8) then 'summer' else 'winter' end || ' average would be '
                    || u1(case when l_mm in (6, 7, 8) then (l_ss.sum_units + l_cu) / (l_ss.units_cnt + 1)
                               else (l_sw.sum_units + l_cu) / (l_sw.units_cnt + 1) end) || ' units a month.';
            end if;
            if l_ss.negative_cnt + l_sw.negative_cnt > 0 then
                l_t := l_t || net_note(1) || ' So these totals are net use, and a lower (more negative) figure means more solar export.';
            end if;
        end if;
        pj(l_f, 'summer_months', bd_analytics.months_json(l_su));
        pj(l_f, 'winter_months', bd_analytics.months_json(l_wi));
        pn(l_f, 'summer_total', l_ss.sum_units);
        pn(l_f, 'summer_count', l_ss.units_cnt);
        pn(l_f, 'summer_avg', round(l_ss.avg_units, 4));
        pn(l_f, 'winter_total', l_sw.sum_units);
        pn(l_f, 'winter_count', l_sw.units_cnt);
        pn(l_f, 'winter_avg', round(l_sw.avg_units, 4));
        pn(l_f, 'diff_total', l_dt);
        pn(l_f, 'diff_avg', round(l_da, 4));
        l_a.answer_text := l_t;
        l_a.method_note := 'Summer = June-August, winter = December-February, taken from the 12 printed history months before the bill month; totals and per-month averages.';
        l_a.facts_json  := l_f.to_clob;
        return l_a;
    end q7;

    ----------------------------------------------------------------------------
    -- Q8 payments
    ----------------------------------------------------------------------------
    function q8(p_c in t_ctx) return t_answer is
        l_a      t_answer := new_answer('Q8');
        l_f      json_object_t := json_object_t();
        l_rows   bd_analytics.t_months := bd_analytics.classify_payments(p_c.bill_id);
        l_src    varchar2(20) := bd_analytics.payment_source(p_c.bill_id);
        l_paid   pls_integer := 0;
        l_over   pls_integer := 0;
        l_part   pls_integer := 0;
        l_unpd   pls_integer := 0;
        l_late   pls_integer := 0;
        l_cred   pls_integer := 0;
        l_nob    pls_integer := 0;
        l_round  boolean := false;
        l_all    t_strs := t_strs();
        l_overs  t_strs := t_strs();
        l_parts  t_strs := t_strs();
        l_partn  t_strs := t_strs();
        l_unps   t_strs := t_strs();
        l_lates  varchar2(4000);
        l_t      t_txt;
        l_cnt    pls_integer := l_rows.count;
        l_item   varchar2(4000);
    begin
        for i in 1 .. l_cnt loop
            l_item := mn(l_rows(i).period) || ' (billed ' || pkr(l_rows(i).bill_amount) || ', '
                || case when l_rows(i).payment_amount is null then 'no payment printed'
                        else 'paid ' || pkr(l_rows(i).payment_amount) end
                || case when l_rows(i).pay_date is not null then ' on ' || dmy(l_rows(i).pay_date) end || ')';
            l_all.extend; l_all(l_all.count) := l_item;
            case l_rows(i).pay_status
                when 'PAID' then
                    l_paid := l_paid + 1;
                    if l_rows(i).payment_amount < l_rows(i).bill_amount then l_round := true; end if;
                when 'OVERPAID' then
                    l_paid := l_paid + 1; l_over := l_over + 1;
                    l_overs.extend; l_overs(l_overs.count) := l_item;
                when 'PARTIAL' then
                    l_part := l_part + 1;
                    l_parts.extend; l_parts(l_parts.count) := l_item;
                    l_partn.extend; l_partn(l_partn.count) := mn(l_rows(i).period);
                when 'UNPAID' then
                    l_unpd := l_unpd + 1;
                    l_unps.extend; l_unps(l_unps.count) := mn(l_rows(i).period) || ' (' || pkr(l_rows(i).bill_amount) || ')';
                when 'LATEST_UNPAID' then
                    l_late := 1;
                    l_lates := mn(l_rows(i).period) || ' (' || pkr(l_rows(i).bill_amount) || ')';
                when 'CREDIT' then
                    l_cred := l_cred + 1;
                else
                    l_nob := l_nob + 1;
            end case;
        end loop;

        if l_cnt = 0 then
            l_t := 'The bill does not print any payment history, so it cannot show whether earlier bills were paid.';
        elsif l_cred > 0 and l_cred + l_nob = l_cnt then
            l_t := 'No payment was needed: all ' || word(l_cred) || ' printed bills in the history (' || mn(l_rows(1).period) || ' to '
                || mn(l_rows(l_cnt).period) || ') are credits (negative amounts from net-metering export), and the payment column is blank.';
        else
            if l_src = 'payment-panel' then
                l_t := 'The bill prints payments for only ' || word(l_cnt) || ' months (the Billing ' || chr(38) || ' Payment History panel), not 12, '
                    || 'so this answer covers those ' || word(l_cnt) || ' months. ';
            else
                l_t := 'Looking at the ' || u(l_cnt) || ' months of bill history (' || mn(l_rows(1).period) || ' to '
                    || mn(l_rows(l_cnt).period) || '): ';
            end if;
            l_t := l_t || case when l_part + l_unpd = 0 and l_late = 0 then 'Yes, every bill shown was paid.'
                               when l_part + l_unpd = 0 then 'Yes, apart from the latest month, which may not have been due yet.'
                               else 'No, not every bill was paid in full.' end;
            l_t := l_t || ' Paid in full: ' || word(l_paid) || ' of ' || word(l_cnt - l_cred - l_nob) || '.';
            if l_src = 'payment-panel' then
                l_t := l_t || ' The rows are: ' || join_list(l_all, '; ') || '.';
            elsif l_over > 0 then
                l_t := l_t || ' Paid more than the bill: ' || join_list(l_overs, '; ') || '.';
            end if;
            if l_part > 0 and l_src <> 'payment-panel' then
                l_t := l_t || ' Partly paid: ' || join_list(l_parts, '; ') || '.';
            elsif l_part > 0 then
                l_t := l_t || ' Partly paid: ' || join_list(l_partn) || '.';
            end if;
            if l_unpd > 0 then
                l_t := l_t || ' Not paid (payment blank or 0): ' || join_list(l_unps) || '.';
            end if;
            if l_late = 1 then
                l_t := l_t || ' The latest month, ' || l_lates || ', shows no payment; it may simply not have been paid yet when this bill was printed.';
            end if;
            if l_cred > 0 then
                l_t := l_t || ' ' || cap(word(l_cred)) || ' month(s) were credits, so nothing was due for them.';
            end if;
            if l_round then
                l_t := l_t || ' Payments within PKR 1 of the bill are counted as paid, because the amount payable is rounded.';
            end if;
            if p_c.arrears > 0 then
                l_t := l_t || ' This bill carries arrears of ' || pkr(p_c.arrears)
                    || case when l_part + l_unpd + l_late > 0 then ', which is consistent with the missed payments' end || '.';
            elsif p_c.arrears < 0 then
                l_t := l_t || ' Your account is in credit (previous dues/arrears ' || pkr(p_c.arrears) || '), so nothing is overdue.';
            elsif p_c.arrears = 0 then
                l_t := l_t || ' Arrears on this bill are ' || pkr(0) || ', so nothing is carried over from earlier months.';
            end if;
        end if;
        ps(l_f, 'source', l_src);
        pn(l_f, 'rows', l_cnt);
        pn(l_f, 'paid', l_paid);
        pn(l_f, 'overpaid', l_over);
        pn(l_f, 'partial', l_part);
        pn(l_f, 'unpaid', l_unpd);
        pn(l_f, 'latest_unpaid', l_late);
        pn(l_f, 'credit', l_cred);
        pn(l_f, 'tolerance_pkr', bd_analytics.c_pay_tolerance);
        pn(l_f, 'arrears', p_c.arrears);
        pj(l_f, 'months', bd_analytics.months_json(l_rows));
        l_a.answer_text := l_t;
        l_a.method_note := 'Each printed month: paid if payment >= bill - PKR 1, partial if 0 < payment < bill, unpaid if blank/0 (the latest month flagged as possibly not yet due), credit if the bill is <= 0.';
        l_a.facts_json  := l_f.to_clob;
        return l_a;
    end q8;

    ----------------------------------------------------------------------------
    -- Q9 last 3 months trend
    ----------------------------------------------------------------------------
    function trend_text(p_m in bd_analytics.t_months) return varchar2 is
        l_steps t_strs := t_strs();
        l_up    pls_integer := 0;
        l_down  pls_integer := 0;
        l_d     number;
        l_tot   number;
        l_pct   number;
    begin
        for i in 2 .. p_m.count loop
            l_d := p_m(i).units - p_m(i - 1).units;
            l_steps.extend;
            l_steps(l_steps.count) := case when l_d > 0 then '+' end || u(l_d);
            if l_d > 0 then l_up := l_up + 1; elsif l_d < 0 then l_down := l_down + 1; end if;
        end loop;
        l_tot := p_m(p_m.count).units - p_m(1).units;
        l_pct := case when p_m(1).units > 0 then pct_of(l_tot, p_m(1).units) end;
        return case when l_up = l_steps.count then 'consumption went up each month'
                    when l_down = l_steps.count then 'consumption went down each month'
                    when l_up = 0 and l_down = 0 then 'consumption stayed the same'
                    else 'consumption moved both ways' end
            || ' (' || join_list(l_steps, ' then ') || ' units)'
            || case when l_tot = 0 then ', ending where it started'
                    else ', ending ' || u(abs(l_tot)) || ' units ' || case when l_tot > 0 then 'higher' else 'lower' end
                         || case when l_pct is not null then ' (' || signed1(l_pct) || '%)' end
                         || ' than ' || mn(p_m(1).period) end;
    end trend_text;

    function q9(p_c in t_ctx) return t_answer is
        l_a   t_answer := new_answer('Q9');
        l_f   json_object_t := json_object_t();
        l_i   bd_analytics.t_months := bd_analytics.last_n(bd_analytics.history_window(p_c.bill_id, 'Y'), 3);
        l_p   bd_analytics.t_months := bd_analytics.last_n(bd_analytics.history_window(p_c.bill_id, 'N'), 3);
        l_tot number;
        l_t   t_txt;
        l_neg pls_integer := 0;
    begin
        if l_i.count < 2 then
            l_t := 'The bill does not print enough monthly units to show a 3-month trend.';
        else
            l_tot := l_i(l_i.count).units - l_i(1).units;
            l_t := case when l_tot > 0 then 'Up. ' when l_tot < 0 then 'Down. ' else 'Flat. ' end
                || 'Over the last ' || word(l_i.count) || ' months, ' || month_units(l_i) || ', ' || trend_text(l_i) || '.';
            if l_i(l_i.count).is_current = 'Y' then
                l_t := l_t || ' This window includes the current bill month.';
                if l_p.count >= 2 then
                    l_t := l_t || ' Looking only at the history months before this bill (' || month_units(l_p) || '), '
                        || trend_text(l_p) || '.';
                end if;
            else
                l_t := l_t || ' The current month''s units are not printed, so these are the last ' || word(l_i.count)
                    || ' history months.';
            end if;
            for i in 1 .. l_i.count loop
                if l_i(i).units < 0 then l_neg := l_neg + 1; end if;
            end loop;
            if l_neg > 0 then
                l_t := l_t || net_note(l_neg) || ' A falling (more negative) figure means more net export.';
            end if;
        end if;
        pj(l_f, 'months', bd_analytics.months_json(l_i));
        pj(l_f, 'months_history_only', bd_analytics.months_json(l_p));
        pn(l_f, 'total_change', l_tot);
        l_a.answer_text := l_t;
        l_a.method_note := 'The 3 most recent months with printed units (including the current month when printed), month-to-month changes and overall change.';
        l_a.facts_json  := l_f.to_clob;
        return l_a;
    end q9;

    ----------------------------------------------------------------------------
    -- Q10 forecast
    ----------------------------------------------------------------------------
    function pair_text(p_c in t_ctx, p_list in varchar2) return varchar2 is
        l_items t_strs := t_strs();
        l_tok   varchar2(20);
        l_d     date;
        i       pls_integer := 1;
    begin
        loop
            l_tok := regexp_substr(p_list, '[^,]+', 1, i);
            exit when l_tok is null;
            l_d := bd_parse.to_period(l_tok);
            l_items.extend;
            l_items(l_items.count) := mn(l_d) || ': ' || u(hist_units(p_c, l_d)) || ' vs ' || mn(add_months(l_d, -12))
                                      || ': ' || u(hist_units(p_c, add_months(l_d, -12)));
            i := i + 1;
        end loop;
        return join_list(l_items, '; ');
    end pair_text;

    function q10(p_c in t_ctx) return t_answer is
        l_a   t_answer := new_answer('Q10');
        l_fc  bd_analytics.t_forecast := bd_analytics.forecast(p_c.bill_id);
        l_rec bd_analytics.t_months := bd_analytics.last_n(bd_analytics.history_window(p_c.bill_id, 'Y'), 3);
        l_t   t_txt;
        l_np  pls_integer := period_count(l_fc.ratio_periods);
    begin
        l_a.is_estimate := 'Y';
        if l_fc.method = 'SEASONAL_RATIO' then
            l_t := 'Estimate: about ' || u(l_fc.forecast_units) || ' units in ' || mn(l_fc.target_period) || '. '
                || 'Method (seasonal ratio): ' || mn(l_fc.base_period) || ', the same month last year, used ' || u(l_fc.base_units)
                || ' units. The recent month' || case when l_np > 1 then 's' end || ' printed in both years ('
                || pair_text(p_c, l_fc.ratio_periods) || ') ' || case when l_np > 1 then 'give' else 'gives' end || ' a this-year to last-year ratio of ' || u(l_fc.ratio_num) || ' / '
                || u(l_fc.ratio_den) || ' = ' || to_char(round(l_fc.ratio, 3), 'FM990.000', 'NLS_NUMERIC_CHARACTERS=''.,''')
                || ', so ' || u(l_fc.base_units) || ' x ' || to_char(round(l_fc.ratio, 3), 'FM990.000', 'NLS_NUMERIC_CHARACTERS=''.,''')
                || ' = about ' || u(l_fc.forecast_units) || ' units.';
            if l_np < 3 then
                l_t := l_t || ' Only ' || word(l_np) || ' of the last 3 months has a printed month a year earlier, so the ratio rests on '
                    || case when l_np = 1 then 'that month' else 'those months' end || '.';
            end if;
            l_t := l_t || ' For comparison, the simple average of the last 3 months (' || month_units(l_rec) || ') is '
                || u1(l_fc.avg3) || ' units.';
        elsif l_fc.method = 'THREE_MONTH_AVG' then
            l_t := 'Estimate: about ' || u(l_fc.forecast_units) || ' units in ' || mn(l_fc.target_period)
                || case when l_fc.forecast_units < 0 then ' (a net export of about ' || u(abs(l_fc.forecast_units)) || ' units)' end
                || ', the average of the last ' || word(l_rec.count) || ' months (' || month_units(l_rec) || ' = '
                || u1(l_fc.avg3) || ' a month). The seasonal-ratio method was not used because '
                || case when l_fc.base_units is null
                        then 'the same month last year (' || mn(l_fc.base_period) || ') is not printed'
                        when l_fc.ratio is not null
                        then 'the year-on-year ratio is too extreme to project from ('
                             || pair_text(p_c, l_fc.ratio_periods) || ' gives ' || u(l_fc.ratio_num) || ' / ' || u(l_fc.ratio_den)
                             || ' = ' || to_char(round(l_fc.ratio, 2), 'FM9990.00', 'NLS_NUMERIC_CHARACTERS=''.,''')
                             || ', which would turn ' || mn(l_fc.base_period) || '''s ' || u(l_fc.base_units) || ' units into '
                             || u(round(l_fc.base_units * l_fc.ratio)) || ')'
                        else l_fc.fallback_reason end || '.';
        else
            l_t := 'The bill does not print enough usage history to estimate next month''s units.';
        end if;
        if l_fc.method <> 'NONE' then
            l_t := l_t || ' Actual use will depend on the weather and your appliance use.';
        end if;
        l_a.answer_text := l_t;
        l_a.method_note := 'Seasonal ratio: units(same month last year) x sum(recent months) / sum(same months a year earlier), using the last 3 months that have a printed year-earlier month; '
                           || 'falls back to the 3-month average when that data is missing, net-metered (<= 0) or the ratio is outside '
                           || bd_analytics.c_ratio_min || '-' || bd_analytics.c_ratio_max || '. Rounded to whole units.';
        l_a.facts_json  := bd_analytics.forecast_json(l_fc);
        return l_a;
    end q10;

    ----------------------------------------------------------------------------
    -- Q11 monthly set-aside
    ----------------------------------------------------------------------------
    function q11(p_c in t_ctx) return t_answer is
        l_a     t_answer := new_answer('Q11');
        l_f     json_object_t := json_object_t();
        l_p     bd_analytics.t_months := bd_analytics.history_window(p_c.bill_id, 'N');
        l_i     bd_analytics.t_months := bd_analytics.history_window(p_c.bill_id, 'Y');
        l_si    bd_analytics.t_stats := bd_analytics.stats(l_i);
        l_src   varchar2(20) := bd_analytics.payment_source(p_c.bill_id);
        l_items t_strs := t_strs();
        l_cnt   pls_integer := 0;
        l_sum   number := 0;
        l_min   number;
        l_max   number;
        l_avg   number;
        l_avg13 number;
        l_rate  number := bd_analytics.effective_rate(p_c.bill_id);
        l_est   number;
        l_nmb   number;
        l_first date;
        l_last  date;
        l_t     t_txt;
    begin
        l_a.is_estimate := 'Y';
        select sum(amount) into l_nmb from bd_charge_line
         where bill_id = p_c.bill_id and lower(printed_label) like '%net metering%';

        if l_src = 'payment-panel' then
            for r in (select period, bill_amount from bd_history
                       where bill_id = p_c.bill_id and source = 'payment-panel' and bill_amount is not null order by period)
            loop
                l_cnt := l_cnt + 1;
                l_sum := l_sum + r.bill_amount;
                l_items.extend;
                l_items(l_items.count) := mn(r.period) || ' ' || pkr(r.bill_amount);
            end loop;
            l_avg := case when l_cnt > 0 then l_sum / l_cnt end;
            if l_rate is not null and l_si.avg_units is not null then
                l_est := round(l_rate * l_si.avg_units);
                l_t := 'Estimate: about ' || pkr(l_est) || ' a month. The bill prints billed amounts for only ' || word(l_cnt)
                    || ' months (' || join_list(l_items) || '; average ' || pkr(round(l_avg, 2)) || '), too few to cover a year, '
                    || 'so this uses the ' || u(l_si.units_cnt) || '-month usage chart instead: an average of ' || u1(l_si.avg_units)
                    || ' units a month (' || mn(l_si.first_period) || ' to ' || mn(l_si.last_period) || ') x this bill''s effective rate of '
                    || pkr(l_rate, 2) || ' per unit (' || pkr(p_c.current_bill) || ' / ' || u(p_c.cur_units) || ' units) = about '
                    || pkr(l_est) || '. This is approximate: slab pricing makes high-use months cost more per unit, and fixed charges do not scale with units.';
            else
                l_t := 'Estimate: about ' || pkr(round(l_avg)) || ' a month, the average of the only ' || word(l_cnt)
                    || ' billed amounts the bill prints (' || join_list(l_items) || '). The bill does not print 12 months of bills, so this is a rough guide.';
                l_est := round(l_avg);
            end if;
            if l_nmb is not null then
                l_t := l_t || ' Because this is a net-metered connection, solar credits can cover much of this: this bill''s Net Metering Benefit was '
                    || pkr(l_nmb) || ' and the amount payable is ' || pkr(p_c.pay_within) || '.';
            end if;
        else
            for i in 1 .. l_p.count loop
                if l_p(i).bill_amount is not null then
                    l_cnt := l_cnt + 1;
                    l_sum := l_sum + l_p(i).bill_amount;
                    l_min := least(nvl(l_min, l_p(i).bill_amount), l_p(i).bill_amount);
                    l_max := greatest(nvl(l_max, l_p(i).bill_amount), l_p(i).bill_amount);
                    l_first := nvl(l_first, l_p(i).period);
                    l_last  := l_p(i).period;
                    l_items.extend;
                    l_items(l_items.count) := mn(l_p(i).period) || ' ' || pkr(l_p(i).bill_amount);
                end if;
            end loop;
            if l_cnt = 0 then
                if l_rate is not null and l_si.avg_units is not null then
                    l_est := round(l_rate * l_si.avg_units);
                    l_t := 'Estimate: about ' || pkr(l_est) || ' a month. The bill does not print past bill amounts, so this is the average of '
                        || u1(l_si.avg_units) || ' units a month x this bill''s effective rate of ' || pkr(l_rate, 2) || ' per unit. Slab pricing makes this approximate.';
                else
                    l_t := 'The bill does not print past bill amounts or enough usage data to work out a monthly amount to set aside.';
                end if;
            else
                l_avg := l_sum / l_cnt;
                if p_c.current_bill is not null then
                    l_avg13 := (l_sum + p_c.current_bill) / (l_cnt + 1);
                end if;
                if l_avg > 0 then
                    l_est := round(l_avg);
                    l_t := 'Estimate: about ' || pkr(l_est) || ' a month. This is the average of the ' || u(l_cnt)
                        || ' bill amounts printed in the history (' || mn(l_first) || ' to ' || mn(l_last) || ', total ' || pkr(l_sum) || '): '
                        || join_list(l_items) || '.'
                        || case when l_avg13 is not null then ' Including this month''s current bill of ' || pkr(p_c.current_bill) || ', the '
                                || u(l_cnt + 1) || '-month average is ' || pkr(round(l_avg13)) || '.' end
                        || ' Your bills ranged from ' || pkr(l_min) || ' to ' || pkr(l_max)
                        || ', so setting aside the average each month evens this out over the year.';
                else
                    l_est := 0;
                    l_t := 'Estimate: on these figures you would not need to set anything aside. The ' || u(l_cnt)
                        || ' bill amounts printed in the history (' || mn(l_first) || ' to ' || mn(l_last) || ': ' || join_list(l_items)
                        || ') average ' || pkr(round(l_avg)) || ', a credit, because net-metering export has outweighed use.'
                        || case when p_c.current_bill is not null then ' This month''s charges were ' || pkr(p_c.current_bill)
                                || ' before credits, and the amount payable is ' || coalesce(pkr(p_c.pay_within), 'not printed')
                                || '. If the solar credits stopped, you would need roughly the current bill each month.' end;
                end if;
            end if;
        end if;
        ps(l_f, 'source', l_src);
        pn(l_f, 'bill_count', l_cnt);
        pn(l_f, 'bill_sum', l_sum);
        pn(l_f, 'bill_avg', round(l_avg, 4));
        pn(l_f, 'bill_avg_incl_current', round(l_avg13, 4));
        pn(l_f, 'effective_rate', round(l_rate, 6));
        pn(l_f, 'avg_units_incl', round(l_si.avg_units, 4));
        pn(l_f, 'units_count_incl', l_si.units_cnt);
        pn(l_f, 'monthly_set_aside', l_est);
        pn(l_f, 'net_metering_benefit', l_nmb);
        l_a.answer_text := l_t;
        l_a.method_note := case when l_src = 'payment-panel'
                                then 'KE prints only 3 billed amounts: effective rate (current bill / units) x average monthly units of the usage chart.'
                                else 'Average of the printed history bill amounts (12 months); the average including the current bill is also given.' end;
        l_a.facts_json  := l_f.to_clob;
        return l_a;
    end q11;

    ----------------------------------------------------------------------------
    -- Q12 same units as last month
    ----------------------------------------------------------------------------
    function q12(p_c in t_ctx) return t_answer is
        l_a    t_answer := new_answer('Q12');
        l_f    json_object_t := json_object_t();
        l_p    bd_analytics.t_months := bd_analytics.history_window(p_c.bill_id, 'N');
        l_lm   bd_analytics.t_month;
        l_lmb  number;
        l_rate number := bd_analytics.effective_rate(p_c.bill_id);
        l_est  number;
        l_t    t_txt;
    begin
        l_a.is_estimate := 'Y';
        l_lm := bd_analytics.find_month(l_p, add_months(p_c.bp, -1));
        l_lmb := l_lm.bill_amount;
        if l_lmb is null and l_lm.period is not null then
            select max(bill_amount) into l_lmb from bd_history
             where bill_id = p_c.bill_id and source = 'payment-panel' and period = l_lm.period;
        end if;

        if p_c.cur_units is not null and p_c.current_bill is not null then
            l_t := 'Estimate: it depends on what "last month" means. (1) If you mean the month on this bill (' || mn(p_c.bp) || ', '
                || u(p_c.cur_units) || ' units), using the same units again would give a bill of roughly ' || pkr(p_c.current_bill)
                || ', the same as this current bill, provided rates and adjustments stay the same'
                || case when p_c.pay_within is not null and abs(p_c.pay_within - p_c.current_bill) >= 1
                        then ' (the amount payable this month, ' || pkr(p_c.pay_within) || ', also includes amounts outside the current bill such as arrears, credits or FPA)' end
                || '.';
        else
            l_t := 'Estimate: it depends on what "last month" means. (1) This bill does not print a single units figure for '
                || mn(p_c.bp) || ', so its units cannot be repeated; its current bill is ' || coalesce(pkr(p_c.current_bill), 'not printed') || '.';
        end if;

        if l_lm.period is not null then
            l_t := l_t || ' (2) If you mean the month before (' || mn(l_lm.period) || ', ' || coalesce(u(l_lm.units), 'units not printed')
                || case when l_lm.units is not null then ' units' end || '), the bill printed for that month was '
                || case when l_lmb is null then 'not shown on this bill'
                        else pkr(l_lmb) || case when l_lmb < 0 then ' (a credit)' end end || '.';
            if l_rate is not null and l_lm.units > 0 then
                l_est := round(l_lm.units * l_rate);
                l_t := l_t || ' At this bill''s average rate of ' || pkr(l_rate, 2) || ' per unit (' || pkr(p_c.current_bill) || ' / '
                    || u(p_c.cur_units) || ' units), ' || u(l_lm.units) || ' units would cost about ' || pkr(l_est) || '.';
            end if;
        else
            l_t := l_t || ' (2) The bill does not show the month before (' || mn(add_months(p_c.bp, -1)) || ').';
        end if;
        l_t := l_t || ' Both figures are rough: an average rate ignores slab changes, fixed charges and month-to-month FPA and tax differences.';

        ps(l_f, 'bill_period', bd_parse.period_to_text(p_c.bp));
        pn(l_f, 'current_units', p_c.cur_units);
        pn(l_f, 'current_bill', p_c.current_bill);
        pn(l_f, 'effective_rate', round(l_rate, 6));
        ps(l_f, 'last_month_period', bd_parse.period_to_text(l_lm.period));
        pn(l_f, 'last_month_units', l_lm.units);
        pn(l_f, 'last_month_printed_bill', l_lmb);
        pn(l_f, 'last_month_units_at_current_rate', l_est);
        l_a.answer_text := l_t;
        l_a.method_note := 'Two readings: same units as this bill month -> about the current bill; previous history month -> its printed bill, and its units x (current bill / current units).';
        l_a.facts_json  := l_f.to_clob;
        return l_a;
    end q12;

    ----------------------------------------------------------------------------
    -- extras
    ----------------------------------------------------------------------------
    function tax_share(p_c in t_ctx) return t_answer is
        l_a     t_answer := new_answer('TAX_SHARE');
        l_f     json_object_t := json_object_t();
        l_items t_strs := t_strs();
        l_dec   pls_integer;
        l_epct  number := ext_num(p_c, '$.percent_split.energy_pct');
        l_tpct  number := ext_num(p_c, '$.percent_split.tax_pct');
        l_tt    number := p_c.total_taxes;
        l_pct   number;
        l_t     t_txt;
        l_arr   json_array_t := json_array_t();
        l_o     json_object_t;
    begin
        select case when count(case when amount <> trunc(amount) then 1 end) > 0 then 2 end
          into l_dec from bd_tax_line where bill_id = p_c.bill_id;
        for r in (select line_type, printed_label, amount from bd_tax_line
                   where bill_id = p_c.bill_id and amount is not null order by amount desc, seq)
        loop
            l_items.extend;
            l_items(l_items.count) := case r.line_type when 'gst' then 'sales tax'
                                                       when 'electricity_duty' then 'electricity duty'
                                                       when 'income_tax' then 'income tax'
                                                       else coalesce(r.printed_label, replace(r.line_type, '_', ' ')) end
                                      || ' (' || pkr(r.amount, l_dec) || ')';
            l_o := json_object_t();
            l_o.put('type', r.line_type);
            ps(l_o, 'label', r.printed_label);
            l_o.put('amount', r.amount);
            l_arr.append(l_o);
        end loop;
        if l_tt is null and l_items.count > 0 then
            select sum(amount) into l_tt from bd_tax_line where bill_id = p_c.bill_id;
        end if;
        if l_tt is null then
            l_t := 'This bill does not print a tax amount, so the tax share cannot be worked out.';
        else
            l_pct := pct_of(l_tt, p_c.current_bill);
            l_t := 'Taxes and duties total ' || pkr(l_tt) || ' out of your current bill of ' || pkr(p_c.current_bill)
                || case when l_pct is not null and p_c.current_bill > 0 then ', or about ' || u1(l_pct) || '%' end || '.';
            if l_epct is not null and l_tpct is not null then
                l_t := l_t || ' The bill shows a split of ' || u(l_epct) || '% energy charges and ' || u(l_tpct) || '% taxes.';
            end if;
            if l_items.count > 0 then
                l_t := l_t || ' The tax lines are ' || join_list(l_items) || '.';
            else
                l_t := l_t || ' The bill prints taxes as one combined figure, so there is no breakdown by tax type.';
            end if;
        end if;
        pn(l_f, 'total_taxes', l_tt);
        pn(l_f, 'current_bill', p_c.current_bill);
        pn(l_f, 'tax_pct_computed', round(l_pct, 4));
        pn(l_f, 'energy_pct_printed', l_epct);
        pn(l_f, 'tax_pct_printed', l_tpct);
        l_f.put('tax_lines', l_arr);
        l_a.answer_text := l_t;
        l_a.method_note := 'Total taxes / current bill x 100; printed percent split and tax lines as printed.';
        l_a.facts_json  := l_f.to_clob;
        return l_a;
    end tax_share;

    function months_above(p_c in t_ctx, p_threshold in number) return t_answer is
        l_a    t_answer := new_answer('MONTHS_ABOVE');
        l_f    json_object_t := json_object_t();
        l_p    bd_analytics.t_months := bd_analytics.history_window(p_c.bill_id, 'N');
        l_hit  bd_analytics.t_months := bd_analytics.t_months();
        l_cnt  pls_integer;
        l_cu   number := p_c.cur_units;
        l_t    t_txt;
        l_incl pls_integer;
    begin
        for i in 1 .. l_p.count loop
            if l_p(i).units > p_threshold then
                l_hit.extend;
                l_hit(l_hit.count) := l_p(i);
            end if;
        end loop;
        l_cnt := l_hit.count;
        l_t := case when l_cnt = 0 then 'None' else cap(word(l_cnt)) end || ' of the ' || u(l_p.count)
            || ' previous months exceeded ' || u(p_threshold) || ' units'
            || case when l_cnt > 0 then ': ' || month_units(l_hit) end || '.';
        if l_cu is null then
            l_t := l_t || ' The current month''s units are not printed, so only the history months are counted.';
        elsif l_cu > p_threshold then
            l_incl := l_cnt + 1;
            l_t := l_t || ' The current month used ' || u(l_cu) || ' units, so including it the count is ' || word(l_incl) || '.';
        else
            l_incl := l_cnt;
            l_t := l_t || ' The current month used ' || u(l_cu) || ' units, so the count is ' || word(l_cnt)
                || ' whether or not the current month is included.';
        end if;
        pn(l_f, 'threshold', p_threshold);
        pn(l_f, 'history_months', l_p.count);
        pn(l_f, 'count_history', l_cnt);
        pn(l_f, 'count_with_current', l_incl);
        pn(l_f, 'current_units', l_cu);
        pj(l_f, 'months_above', bd_analytics.months_json(l_hit));
        l_a.answer_text := l_t;
        l_a.method_note := 'Count of printed history months before the bill month with units strictly above the threshold; current month checked separately.';
        l_a.facts_json  := l_f.to_clob;
        return l_a;
    end months_above;

    ----------------------------------------------------------------------------
    -- public
    ----------------------------------------------------------------------------
    function norm_qid(p_qid in varchar2) return varchar2 is
        l_q varchar2(20) := upper(trim(p_qid));
    begin
        if regexp_like(l_q, '^[0-9]+$') then
            l_q := 'Q' || l_q;
        end if;
        if not regexp_like(l_q, '^Q([1-9]|1[0-2])$') then
            bd_core.raise_bd('BD-00502', 'unknown question id ' || p_qid);
        end if;
        return l_q;
    end norm_qid;

    function question_text(p_qid in varchar2) return varchar2 is
    begin
        return case norm_qid(p_qid)
            when 'Q1'  then 'Is this a net-metered (solar) connection or a standard connection? How did you tell?'
            when 'Q2'  then 'Which month in the last 12 months had the highest units consumed?'
            when 'Q3'  then 'How much fuel adjustment am I being charged (shown as FPA or FCA on the bill), and for which month?'
            when 'Q4'  then 'If I don''t pay on time, what late payment surcharges will be added?'
            when 'Q5'  then 'Am I consuming more units than in the same month last year?'
            when 'Q6'  then 'What are my average monthly units consumed, and how does this month compare?'
            when 'Q7'  then 'How many more units do I consume in summer (June-August) than in winter (December-February)?'
            when 'Q8'  then 'Looking at the payments for the 12 months shown on the bill, have I been paying every bill?'
            when 'Q9'  then 'Have my units consumed gone up or down over the last 3 months?'
            when 'Q10' then 'Based on the 12 months trend, how many units should I expect to consume next month?'
            when 'Q11' then 'If I wanted to spread my electricity cost evenly across the year, how much should I set aside each month?'
            when 'Q12' then 'If I consume the same units as last month, what would my bill be roughly?'
        end;
    end question_text;

    function answer_canonical(p_bill_id in number, p_qid in varchar2) return t_answer is
        l_q varchar2(20) := norm_qid(p_qid);
        l_c t_ctx := load_ctx(p_bill_id);
    begin
        return case l_q
            when 'Q1'  then q1(l_c)  when 'Q2'  then q2(l_c)  when 'Q3'  then q3(l_c)
            when 'Q4'  then q4(l_c)  when 'Q5'  then q5(l_c)  when 'Q6'  then q6(l_c)
            when 'Q7'  then q7(l_c)  when 'Q8'  then q8(l_c)  when 'Q9'  then q9(l_c)
            when 'Q10' then q10(l_c) when 'Q11' then q11(l_c) else q12(l_c)
        end;
    end answer_canonical;

    function answer_text(p_bill_id in number, p_qid in varchar2) return clob is
    begin
        return answer_canonical(p_bill_id, p_qid).answer_text;
    end answer_text;

    function answer_facts(p_bill_id in number, p_qid in varchar2) return clob is
    begin
        return answer_canonical(p_bill_id, p_qid).facts_json;
    end answer_facts;

    function answer_extra(p_bill_id in number, p_kind in varchar2, p_param in number default null) return t_answer is
        l_c t_ctx := load_ctx(p_bill_id);
    begin
        case upper(p_kind)
            when 'TAX_SHARE'    then return tax_share(l_c);
            when 'MONTHS_ABOVE' then return months_above(l_c, nvl(p_param, 200));
            else bd_core.raise_bd('BD-00502', 'unknown extra question ' || p_kind);
        end case;
        return null;
    end answer_extra;

    procedure answer_all(p_bill_id in number) is
        l_a     t_answer;
        l_empty t_answer;
        l_q     varchar2(4000);
        l_code  varchar2(100);
    begin
        select regexp_replace(bill_code, '^FX_', '') into l_code from bd_bill where bill_id = p_bill_id;
        for i in 1 .. 12 loop
            -- one failing builder must not cost the other 11 answers
            begin
                l_a := answer_canonical(p_bill_id, 'Q' || i);
            exception
                when others then
                    l_a := l_empty;
                    l_a.question_id := 'Q' || i;
                    l_a.answer_text := 'We could not work out this answer from the figures read from this bill, '
                        || 'so no number is given here rather than a possibly wrong one.';
                    l_a.method_note := 'The calculation for this question stopped on an unexpected value in the bill data.';
                    l_a.is_estimate := 'N';
                    l_a.facts_json  := json_object('error' value substr(dbms_utility.format_error_stack, 1, 1000),
                                                   'backtrace' value substr(dbms_utility.format_error_backtrace, 1, 1000));
            end;
            select max(question) into l_q
              from bd_question_template
             where bill_code = l_code and question_id = 'Q' || i;
            l_q := coalesce(l_q, question_text('Q' || i));
            merge into bd_answer t
            using (select p_bill_id bill_id, 'Q' || i question_id from dual) s
               on (t.bill_id = s.bill_id and t.question_id = s.question_id)
             when matched then update
                  set t.question = l_q, t.answer = l_a.answer_text, t.method_note = l_a.method_note,
                      t.is_estimate = l_a.is_estimate, t.facts_json = l_a.facts_json,
                      t.source = 'CANONICAL', t.model = null, t.llm_log_id = null, t.intent = 'Q' || i
             when not matched then insert (bill_id, question_id, intent, question, answer, method_note, is_estimate, facts_json, source)
                  values (p_bill_id, 'Q' || i, 'Q' || i, l_q, l_a.answer_text, l_a.method_note, l_a.is_estimate, l_a.facts_json, 'CANONICAL');
        end loop;
    exception
        when no_data_found then
            bd_core.raise_bd('BD-00503', 'bill ' || p_bill_id || ' not found');
    end answer_all;

end bd_qa;
/
