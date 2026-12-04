create or replace package body bd_validate
as
    c_eps constant number := 0.005;

    type t_check is record (
        id       varchar2(100),
        status   varchar2(10),
        message  varchar2(4000),
        fields   varchar2(1000),          -- comma separated paths
        expected number,
        actual   number
    );
    type t_checks is table of t_check index by pls_integer;

    type t_field is record (
        num  number,
        dt   date,
        txt  varchar2(4000),
        conf varchar2(10)
    );
    type t_fields is table of t_field index by varchar2(60);

    ----------------------------------------------------------------------------
    procedure add(
        p_checks   in out nocopy t_checks,
        p_id       in varchar2,
        p_status   in varchar2,
        p_message  in varchar2,
        p_fields   in varchar2,
        p_expected in number default null,
        p_actual   in number default null
    ) is
        l_c t_check;
    begin
        l_c.id := p_id; l_c.status := p_status; l_c.message := substr(p_message, 1, 4000);
        l_c.fields := p_fields; l_c.expected := p_expected; l_c.actual := p_actual;
        p_checks(p_checks.count + 1) := l_c;
    end add;

    -- numeric comparison with the ±1 tolerance
    procedure add_num(
        p_checks   in out nocopy t_checks,
        p_id       in varchar2,
        p_label    in varchar2,
        p_fields   in varchar2,
        p_expected in number,          -- computed from the parts
        p_actual   in number           -- printed figure
    ) is
        l_diff number;
    begin
        if p_expected is null or p_actual is null then
            add(p_checks, p_id, 'skip', p_label || ': input missing', p_fields);
            return;
        end if;
        l_diff := abs(p_expected - p_actual);
        add(p_checks, p_id,
            case when l_diff < c_eps then 'pass' when l_diff <= c_tolerance then 'warn' else 'fail' end,
            p_label || ': computed ' || to_char(p_expected, 'TM9', 'NLS_NUMERIC_CHARACTERS=''.,''')
                    || ' vs printed ' || to_char(p_actual, 'TM9', 'NLS_NUMERIC_CHARACTERS=''.,''')
                    || case when l_diff >= c_eps then ' (off by '
                            || to_char(round(p_actual - p_expected, 2), 'TM9', 'NLS_NUMERIC_CHARACTERS=''.,''') || ')' end,
            p_fields, p_expected, p_actual);
    end add_num;

    procedure add_bool(
        p_checks  in out nocopy t_checks,
        p_id      in varchar2,
        p_ok      in boolean,              -- null = skip
        p_message in varchar2,
        p_fields  in varchar2
    ) is
    begin
        add(p_checks, p_id, case when p_ok is null then 'skip' when p_ok then 'pass' else 'fail' end,
            p_message, p_fields);
    end add_bool;

    ----------------------------------------------------------------------------
    function compute(p_bill_id in number, o_family out varchar2) return t_checks
    is
        l_checks t_checks;
        l_f      t_fields;
        l_family varchar2(1);
        l_regs   pls_integer;
        l_mf     number;
        l_sum    number;
        l_cnt    pls_integer;
        l_energy number;
        l_subsidy number;
        l_fpa    number;
        l_bm     date;
        l_rd     date;
        l_isd    date;
        l_due    date;

        function fnum(p_name in varchar2) return number is
        begin
            return case when l_f.exists(p_name) then l_f(p_name).num end;
        end fnum;
        function fdate(p_name in varchar2) return date is
        begin
            return case when l_f.exists(p_name) then l_f(p_name).dt end;
        end fdate;
    begin
        begin
            select layout_family into l_family from bd_bill where bill_id = p_bill_id;
        exception
            when no_data_found then
                bd_core.raise_bd('BD-00401', 'Bill ' || p_bill_id || ' not found');
        end;
        o_family := l_family;

        for r in (select field_name, value_num, value_date, value_text, confidence
                    from bd_field where bill_id = p_bill_id) loop
            l_f(r.field_name).num  := r.value_num;
            l_f(r.field_name).dt   := r.value_date;
            l_f(r.field_name).txt  := r.value_text;
            l_f(r.field_name).conf := r.confidence;
        end loop;

        -- 1. readings vs units (single-register meters only)
        select count(*), max(nvl(mf, 1)) into l_regs, l_mf
          from bd_meter_register where bill_id = p_bill_id;
        if l_regs > 1 then
            add(l_checks, 'readings_units', 'skip', l_regs || ' meter registers: no single reading pair',
                'fields.previous_reading,fields.current_reading,fields.units_consumed');
        else
            add_num(l_checks, 'readings_units', '(current - previous) x MF = units',
                    'fields.previous_reading,fields.current_reading,fields.units_consumed',
                    (fnum('current_reading') - fnum('previous_reading')) * nvl(l_mf, 1),
                    fnum('units_consumed'));
        end if;

        -- 2. sum(charges) = total_charges
        select count(*), sum(amount) into l_cnt, l_sum
          from bd_charge_line where bill_id = p_bill_id and include_in_l1 = 'Y' and amount is not null;
        if fnum('total_charges') is null then
            add(l_checks, 'charges_sum', 'skip', 'No printed charges subtotal', 'charge_lines,fields.total_charges');
        else
            add_num(l_checks, 'charges_sum', 'sum(charge lines) = total_charges',
                    'charge_lines,fields.total_charges', case when l_cnt > 0 then l_sum end, fnum('total_charges'));
        end if;

        -- 3. sum(taxes) = total_taxes (only when tax lines are printed)
        select count(*), sum(amount) into l_cnt, l_sum
          from bd_tax_line where bill_id = p_bill_id and include_in_l1 = 'Y' and amount is not null;
        if l_cnt = 0 or fnum('total_taxes') is null then
            add(l_checks, 'taxes_sum', 'skip', 'No tax lines or no printed tax total', 'tax_lines,fields.total_taxes');
        else
            add_num(l_checks, 'taxes_sum', 'sum(tax lines) = total_taxes',
                    'tax_lines,fields.total_taxes', l_sum, fnum('total_taxes'));
        end if;

        -- 4/5/6. family-specific bill totals
        if l_family = 'A' then
            add_num(l_checks, 'charges_taxes_bill', 'total_charges + total_taxes = current_bill',
                    'fields.total_charges,fields.total_taxes,fields.current_bill',
                    fnum('total_charges') + fnum('total_taxes'), fnum('current_bill'));
        elsif l_family in ('B', 'C', 'E') then
            select sum(case when line_type = 'energy'  then amount end),
                   sum(case when line_type = 'subsidy' then amount end),
                   sum(case when line_type = 'fpa'     then amount end)
              into l_energy, l_subsidy, l_fpa
              from bd_charge_line
             where bill_id = p_bill_id and include_in_l1 = 'Y' and amount is not null;
            add_num(l_checks, 'net_taxes_bill', 'energy + subsidy + total_taxes = current_bill',
                    'charge_lines,fields.total_taxes,fields.current_bill',
                    l_energy + nvl(l_subsidy, 0) + fnum('total_taxes'), fnum('current_bill'));
            add_num(l_checks, 'bill_fpa_arrears_payable', 'current_bill + total_fpa + arrears = payable_within_due_date',
                    'fields.current_bill,charge_lines,fields.arrears,fields.payable_within_due_date',
                    fnum('current_bill') + nvl(l_fpa, 0) + nvl(fnum('arrears'), 0),
                    fnum('payable_within_due_date'));
        end if;

        -- 7. payable after >= payable within
        add_bool(l_checks, 'payable_after_ge_within',
                 case when fnum('payable_after_due_date') is not null and fnum('payable_within_due_date') is not null
                      then fnum('payable_after_due_date') >= fnum('payable_within_due_date') - c_eps end,
                 'payable_after_due_date >= payable_within_due_date',
                 'fields.payable_after_due_date,fields.payable_within_due_date');

        -- 8/9/10. dates
        l_bm  := fdate('bill_month');
        l_rd  := fdate('reading_date');
        l_isd := fdate('issue_date');
        l_due := fdate('due_date');
        add_bool(l_checks, 'issue_after_reading',
                 case when l_rd is not null and l_isd is not null then l_isd >= l_rd end,
                 'issue_date >= reading_date', 'fields.issue_date,fields.reading_date');
        add_bool(l_checks, 'due_after_issue',
                 case when l_due is not null and l_isd is not null then l_due > l_isd end,
                 'due_date > issue_date', 'fields.due_date,fields.issue_date');
        add_bool(l_checks, 'bill_month_dates',
                 case when l_bm is not null and coalesce(l_rd, l_isd) is not null
                      then l_bm between add_months(trunc(coalesce(l_rd, l_isd), 'MM'), -1)
                                    and trunc(coalesce(l_isd, l_rd), 'MM') end,
                 'bill_month matches the reading / issue dates', 'fields.bill_month,fields.reading_date,fields.issue_date');

        -- 11/12. history per source: unique months, no gaps
        for s in (select source, count(*) cnt, count(period) cnt_p, count(distinct period) cnt_d,
                         min(period) min_p, max(period) max_p
                    from bd_history where bill_id = p_bill_id group by source order by source) loop
            add_bool(l_checks, 'history_unique:' || s.source, s.cnt_p = s.cnt_d,
                     s.source || ': ' || s.cnt_d || ' distinct of ' || s.cnt_p || ' periods'
                     || case when s.cnt > s.cnt_p then ' (' || (s.cnt - s.cnt_p) || ' unreadable)' end,
                     case when s.source = 'payment-panel' then 'payments' else 'history' end);
            if s.source <> 'payment-panel' then
                add_bool(l_checks, 'history_gaps:' || s.source,
                         case when s.cnt_d > 0 then months_between(s.max_p, s.min_p) + 1 = s.cnt_d end,
                         s.source || ': ' || bd_parse.period_to_text(s.min_p) || '..' || bd_parse.period_to_text(s.max_p)
                         || ', ' || s.cnt_d || ' months', 'history');
            end if;
        end loop;

        -- 13. KE bar chart: last bar = bill month and current units
        for b in (select period, units
                    from bd_history
                   where bill_id = p_bill_id and source = 'bar-chart'
                   order by seq desc fetch first 1 row only) loop
            add_bool(l_checks, 'history_last_bar',
                     case when l_bm is not null and fnum('units_consumed') is not null
                          then b.period = l_bm and b.units = fnum('units_consumed') end,
                     'last bar ' || bd_parse.period_to_text(b.period) || ' / ' || b.units
                     || ' = bill month / units_consumed', 'history,fields.units_consumed');
        end loop;

        -- 14. table history ends at the bill month or the month before
        for t in (select max(period) max_p from bd_history
                   where bill_id = p_bill_id and source = 'table' having count(*) > 0) loop
            add_bool(l_checks, 'history_window',
                     case when l_bm is not null and t.max_p is not null
                          then t.max_p in (l_bm, add_months(l_bm, -1)) end,
                     'history table ends ' || bd_parse.period_to_text(t.max_p) || ' (bill month '
                     || bd_parse.period_to_text(l_bm) || ')', 'history');
        end loop;

        -- 15. low-confidence Level 1 fields
        declare
            l_name varchar2(60) := l_f.first;
        begin
            while l_name is not null loop
                if l_f(l_name).conf = 'low' then
                    add(l_checks, 'low_confidence:' || l_name, 'review',
                        l_name || ' was read with low confidence', 'fields.' || l_name);
                end if;
                l_name := l_f.next(l_name);
            end loop;
        end;

        return l_checks;
    end compute;

    ----------------------------------------------------------------------------
    function to_json_text(p_bill_id in number, p_checks in t_checks, p_family in varchar2) return clob
    is
        l_root   json_object_t := json_object_t();
        l_arr    json_array_t  := json_array_t();
        l_ff     json_array_t  := json_array_t();
        l_seen   varchar2(4000) := ',';
        l_obj    json_object_t;
        l_flds   json_array_t;
        l_fail   pls_integer := 0;
        l_warn   pls_integer := 0;
        l_review pls_integer := 0;
        l_old    clob;
        l_path   varchar2(200);
    begin
        for i in 1 .. p_checks.count loop
            l_obj := json_object_t();
            l_obj.put('id', p_checks(i).id);
            l_obj.put('status', p_checks(i).status);
            l_obj.put('message', p_checks(i).message);
            l_flds := json_array_t();
            for j in 1 .. regexp_count(p_checks(i).fields, '[^,]+') loop
                l_path := regexp_substr(p_checks(i).fields, '[^,]+', 1, j);
                l_flds.append(l_path);
                if p_checks(i).status in ('fail', 'review') and instr(l_seen, ',' || l_path || ',') = 0 then
                    l_ff.append(l_path);
                    l_seen := l_seen || l_path || ',';
                end if;
            end loop;
            l_obj.put('fields', l_flds);
            if p_checks(i).expected is not null or p_checks(i).actual is not null then
                l_obj.put('expected', p_checks(i).expected);
                l_obj.put('actual', p_checks(i).actual);
                l_obj.put('diff', round(p_checks(i).actual - p_checks(i).expected, 2));
            end if;
            l_arr.append(l_obj);
            case p_checks(i).status
                when 'fail'   then l_fail := l_fail + 1;
                when 'warn'   then l_warn := l_warn + 1;
                when 'review' then l_review := l_review + 1;
                else null;
            end case;
        end loop;

        l_root.put('bill_id', p_bill_id);
        l_root.put('layout_family', p_family);
        l_root.put('tolerance', c_tolerance);
        l_root.put('ok', l_fail = 0);
        l_root.put('fail_count', l_fail);
        l_root.put('warn_count', l_warn);
        l_root.put('review_count', l_review);
        l_root.put('checks', l_arr);
        l_root.put('failed_fields', l_ff);

        -- carry the normaliser's flags over
        select flags_json into l_old from bd_bill where bill_id = p_bill_id;
        if l_old is not null then
            declare
                l_prev json_object_t := json_object_t.parse(l_old);
            begin
                if l_prev.has('extract_flags') then
                    l_root.put('extract_flags', l_prev.get_array('extract_flags'));
                end if;
            end;
        end if;
        if not l_root.has('extract_flags') then
            l_root.put('extract_flags', json_array_t());
        end if;
        return l_root.to_clob;
    end to_json_text;

    ----------------------------------------------------------------------------
    function evaluate(p_bill_id in number) return clob
    is
        l_family varchar2(1);
        l_checks t_checks;
    begin
        l_checks := compute(p_bill_id, l_family);
        return to_json_text(p_bill_id, l_checks, l_family);
    end evaluate;

    function run(p_bill_id in number) return clob
    is
        l_json clob;
    begin
        l_json := evaluate(p_bill_id);
        update bd_bill
           set flags_json = l_json,
               status     = case when status in ('NEW', 'EXTRACTING', 'EXTRACTED') then 'VALIDATED' else status end
         where bill_id = p_bill_id;
        return l_json;
    end run;

    procedure run(p_bill_id in number)
    is
        l_json clob;
    begin
        l_json := run(p_bill_id);
    end run;

    function failed_fields(p_bill_id in number) return varchar2
    is
        l_root json_object_t := json_object_t.parse(evaluate(p_bill_id));
    begin
        return l_root.get_array('failed_fields').to_string;
    end failed_fields;

    function failed_checks_text(p_bill_id in number) return clob
    is
        l_family varchar2(1);
        l_checks t_checks;
        l_out    clob;
    begin
        l_checks := compute(p_bill_id, l_family);
        for i in 1 .. l_checks.count loop
            if l_checks(i).status in ('fail', 'review') then
                l_out := l_out || '- [' || l_checks(i).id || '] paths: '
                         || replace(l_checks(i).fields, ',', ', ') || ' -- ' || l_checks(i).message || chr(10);
            end if;
        end loop;
        return l_out;
    end failed_checks_text;

    function fail_count(p_bill_id in number, p_path in varchar2) return pls_integer
    is
        l_family varchar2(1);
        l_checks t_checks;
        l_n      pls_integer := 0;
    begin
        l_checks := compute(p_bill_id, l_family);
        for i in 1 .. l_checks.count loop
            if l_checks(i).status = 'fail'
               and instr(',' || l_checks(i).fields || ',', ',' || p_path || ',') > 0 then
                l_n := l_n + 1;
            end if;
        end loop;
        return l_n;
    end fail_count;

end bd_validate;
/
