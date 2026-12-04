create or replace package body bd_analytics
as
    ----------------------------------------------------------------------------
    function l1_num(p_bill_id in number, p_path in varchar2) return number
    is
        l_json clob;
    begin
        select l1_json into l_json from bd_bill where bill_id = p_bill_id;
        return json_value(l_json, p_path returning number null on error);
    exception
        when no_data_found then
            return null;
    end l1_num;

    function l1_text(p_bill_id in number, p_path in varchar2) return varchar2
    is
        l_json clob;
    begin
        select l1_json into l_json from bd_bill where bill_id = p_bill_id;
        return json_value(l_json, p_path returning varchar2(4000) null on error);
    exception
        when no_data_found then
            return null;
    end l1_text;

    ----------------------------------------------------------------------------
    function usage_source(p_bill_id in number) return varchar2
    is
        l_src varchar2(20);
    begin
        select max(source) keep (dense_rank first order by case source when 'bar-chart' then 1 else 2 end)
          into l_src
          from bd_history
         where bill_id = p_bill_id
           and source in ('bar-chart', 'table');
        return l_src;
    end usage_source;

    ----------------------------------------------------------------------------
    function bill_period(p_bill_id in number) return date
    is
        l_txt varchar2(20) := l1_text(p_bill_id, '$.bill_month');
        l_d   date;
    begin
        if l_txt is not null then
            l_d := bd_parse.to_period(l_txt);
        end if;
        if l_d is null then
            select add_months(max(period), 1) into l_d
              from bd_history
             where bill_id = p_bill_id and source = usage_source(p_bill_id);
        end if;
        return l_d;
    end bill_period;

    ----------------------------------------------------------------------------
    function current_units(p_bill_id in number) return number
    is
        l_u number := l1_num(p_bill_id, '$.units_consumed');
    begin
        if l_u is null then
            select max(units) into l_u
              from bd_history
             where bill_id = p_bill_id
               and source = usage_source(p_bill_id)
               and period = bill_period(p_bill_id);
        end if;
        return l_u;
    end current_units;

    ----------------------------------------------------------------------------
    function history_window(p_bill_id in number, p_include_current in varchar2 default 'N') return t_months
    is
        l_src    varchar2(20) := usage_source(p_bill_id);
        l_bp     date         := bill_period(p_bill_id);
        l_res    t_months     := t_months();
        l_cur    t_month;
        l_found  boolean      := false;
    begin
        for r in (select *
                    from (select h.period, h.label_printed, h.units, h.bill_amount, h.payment_amount, h.pay_date
                            from bd_history h
                           where h.bill_id = p_bill_id
                             and h.source  = l_src
                             and h.period is not null
                             and (l_bp is null or h.period < l_bp)
                           order by h.period desc
                           fetch first 12 rows only)
                   order by period)
        loop
            l_res.extend;
            l_res(l_res.count).period         := r.period;
            l_res(l_res.count).label          := r.label_printed;
            l_res(l_res.count).units          := r.units;
            l_res(l_res.count).bill_amount    := r.bill_amount;
            l_res(l_res.count).payment_amount := r.payment_amount;
            l_res(l_res.count).pay_date       := r.pay_date;
            l_res(l_res.count).is_current     := 'N';
        end loop;

        if upper(p_include_current) = 'Y' and l_bp is not null then
            for r in (select h.label_printed, h.units, h.bill_amount, h.payment_amount
                        from bd_history h
                       where h.bill_id = p_bill_id and h.source = l_src and h.period = l_bp
                       fetch first 1 row only)
            loop
                l_found := true;
                l_cur.label          := r.label_printed;
                l_cur.units          := coalesce(r.units, l1_num(p_bill_id, '$.units_consumed'));
                l_cur.bill_amount    := coalesce(r.bill_amount, l1_num(p_bill_id, '$.current_bill'));
                l_cur.payment_amount := r.payment_amount;
            end loop;
            if not l_found then
                l_cur.label       := 'current bill';
                l_cur.units       := l1_num(p_bill_id, '$.units_consumed');
                l_cur.bill_amount := l1_num(p_bill_id, '$.current_bill');
            end if;
            if l_cur.units is not null then
                l_cur.period     := l_bp;
                l_cur.is_current := 'Y';
                l_res.extend;
                l_res(l_res.count) := l_cur;
            end if;
        end if;
        return l_res;
    end history_window;

    ----------------------------------------------------------------------------
    function stats(p_months in t_months) return t_stats
    is
        l_s t_stats;
    begin
        l_s.month_cnt    := p_months.count;
        l_s.units_cnt    := 0;
        l_s.negative_cnt := 0;
        for i in 1 .. p_months.count loop
            if p_months(i).units is not null then
                l_s.units_cnt := l_s.units_cnt + 1;
                l_s.sum_units := nvl(l_s.sum_units, 0) + p_months(i).units;
                if p_months(i).units < 0 then
                    l_s.negative_cnt := l_s.negative_cnt + 1;
                end if;
                if l_s.max_units is null or p_months(i).units > l_s.max_units then
                    l_s.max_units := p_months(i).units;
                end if;
                if l_s.min_units is null or p_months(i).units < l_s.min_units then
                    l_s.min_units := p_months(i).units;
                end if;
            end if;
            if l_s.first_period is null then
                l_s.first_period := p_months(i).period;
            end if;
            l_s.last_period := p_months(i).period;
        end loop;
        if l_s.units_cnt > 0 then
            l_s.avg_units := l_s.sum_units / l_s.units_cnt;
            for i in 1 .. p_months.count loop
                if p_months(i).units = l_s.max_units then
                    l_s.max_periods := l_s.max_periods || case when l_s.max_periods is not null then ',' end
                                       || bd_parse.period_to_text(p_months(i).period);
                end if;
                if p_months(i).units = l_s.min_units then
                    l_s.min_periods := l_s.min_periods || case when l_s.min_periods is not null then ',' end
                                       || bd_parse.period_to_text(p_months(i).period);
                end if;
            end loop;
        end if;
        return l_s;
    end stats;

    ----------------------------------------------------------------------------
    function find_month(p_months in t_months, p_period in date) return t_month
    is
        l_none t_month;
    begin
        for i in 1 .. p_months.count loop
            if p_months(i).period = p_period then
                return p_months(i);
            end if;
        end loop;
        return l_none;
    end find_month;

    ----------------------------------------------------------------------------
    function same_month_last_year(p_bill_id in number) return t_month
    is
        l_m  t_month;
        l_bp date := bill_period(p_bill_id);
    begin
        for r in (select period, label_printed, units, bill_amount, payment_amount, pay_date
                    from bd_history
                   where bill_id = p_bill_id
                     and source  = usage_source(p_bill_id)
                     and period  = add_months(l_bp, -12)
                   fetch first 1 row only)
        loop
            l_m.period         := r.period;
            l_m.label          := r.label_printed;
            l_m.units          := r.units;
            l_m.bill_amount    := r.bill_amount;
            l_m.payment_amount := r.payment_amount;
            l_m.pay_date       := r.pay_date;
            l_m.is_current     := 'N';
        end loop;
        return l_m;
    end same_month_last_year;

    ----------------------------------------------------------------------------
    function season(p_months in t_months, p_season in varchar2) return t_months
    is
        l_res t_months := t_months();
        l_mm  pls_integer;
    begin
        for i in 1 .. p_months.count loop
            l_mm := extract(month from p_months(i).period);
            if (upper(p_season) = 'SUMMER' and l_mm in (6, 7, 8))
               or (upper(p_season) = 'WINTER' and l_mm in (12, 1, 2)) then
                l_res.extend;
                l_res(l_res.count) := p_months(i);
            end if;
        end loop;
        return l_res;
    end season;

    ----------------------------------------------------------------------------
    function last_n(p_months in t_months, p_n in pls_integer) return t_months
    is
        l_rev t_months := t_months();
        l_res t_months := t_months();
    begin
        for i in reverse 1 .. p_months.count loop
            exit when l_rev.count >= p_n;
            if p_months(i).units is not null then
                l_rev.extend;
                l_rev(l_rev.count) := p_months(i);
            end if;
        end loop;
        for i in reverse 1 .. l_rev.count loop
            l_res.extend;
            l_res(l_res.count) := l_rev(i);
        end loop;
        return l_res;
    end last_n;

    ----------------------------------------------------------------------------
    function period_list(p_months in t_months) return varchar2
    is
        l_txt varchar2(4000);
    begin
        for i in 1 .. p_months.count loop
            l_txt := l_txt || case when i > 1 then ',' end || bd_parse.period_to_text(p_months(i).period);
        end loop;
        return l_txt;
    end period_list;

    ----------------------------------------------------------------------------
    function forecast(p_bill_id in number) return t_forecast
    is
        l_fc      t_forecast;
        l_incl    t_months := history_window(p_bill_id, 'Y');
        l_all     t_months := t_months();
        l_recent  t_months;
        l_base    t_month;
        l_ly      t_month;
        l_bp      date     := bill_period(p_bill_id);
        l_bad     boolean  := false;
        l_pairs   pls_integer := 0;
        l_sum     number := 0;
        l_units   varchar2(400);
    begin
        l_fc.method := 'NONE';
        if l_bp is null then
            l_fc.fallback_reason := 'bill month unknown';
            return l_fc;
        end if;
        l_fc.target_period := add_months(l_bp, 1);
        l_fc.base_period   := add_months(l_fc.target_period, -12);

        -- every printed usage month (a year-earlier month may sit before the window)
        for r in (select period, units from bd_history
                   where bill_id = p_bill_id and source = usage_source(p_bill_id) and period is not null
                   order by period)
        loop
            l_all.extend;
            l_all(l_all.count).period := r.period;
            l_all(l_all.count).units  := r.units;
        end loop;

        -- 3-month average (fallback, also shown for comparison)
        l_recent := last_n(l_incl, 3);
        if l_recent.count > 0 then
            for i in 1 .. l_recent.count loop
                l_sum   := l_sum + l_recent(i).units;
                l_units := l_units || case when i > 1 then ',' end || to_char(l_recent(i).units, 'TM9', 'NLS_NUMERIC_CHARACTERS=''.,''');
            end loop;
            l_fc.avg3         := l_sum / l_recent.count;
            l_fc.avg3_periods := period_list(l_recent);
            l_fc.avg3_units   := l_units;
        end if;

        -- seasonal ratio
        l_base := find_month(l_all, l_fc.base_period);
        l_fc.base_units := l_base.units;
        if l_base.units is not null then
            l_fc.ratio_num := 0;
            l_fc.ratio_den := 0;
            for i in 1 .. l_recent.count loop
                l_ly := find_month(l_all, add_months(l_recent(i).period, -12));
                if l_ly.units is not null then
                    l_pairs := l_pairs + 1;
                    l_fc.ratio_num := l_fc.ratio_num + l_recent(i).units;
                    l_fc.ratio_den := l_fc.ratio_den + l_ly.units;
                    l_fc.ratio_periods := l_fc.ratio_periods || case when l_pairs > 1 then ',' end
                                          || bd_parse.period_to_text(l_recent(i).period);
                    if l_recent(i).units <= 0 or l_ly.units <= 0 then
                        l_bad := true;
                    end if;
                end if;
            end loop;
        end if;

        if l_base.units is null then
            l_fc.fallback_reason := 'the same month last year is not printed';
        elsif l_pairs = 0 then
            l_fc.fallback_reason := 'none of the last 3 months has a printed month a year earlier';
        elsif l_bad or l_base.units <= 0 or l_fc.ratio_den <= 0 then
            l_fc.fallback_reason := 'zero or negative (net-metered) units make a ratio meaningless';
        else
            l_fc.ratio := l_fc.ratio_num / l_fc.ratio_den;
            if l_fc.ratio < c_ratio_min or l_fc.ratio > c_ratio_max then
                l_fc.fallback_reason := 'the year-on-year ratio is too extreme to project from';
            else
                l_fc.method         := 'SEASONAL_RATIO';
                l_fc.raw_value      := l_base.units * l_fc.ratio;
                l_fc.forecast_units := round(l_fc.raw_value);
            end if;
        end if;

        if l_fc.method = 'NONE' and l_fc.avg3 is not null then
            l_fc.method         := 'THREE_MONTH_AVG';
            l_fc.raw_value      := l_fc.avg3;
            l_fc.forecast_units := round(l_fc.avg3);
        end if;
        return l_fc;
    end forecast;

    ----------------------------------------------------------------------------
    function payment_source(p_bill_id in number) return varchar2
    is
        l_cnt pls_integer;
    begin
        select count(*) into l_cnt from bd_history where bill_id = p_bill_id and source = 'payment-panel';
        if l_cnt > 0 then
            return 'payment-panel';
        end if;
        select count(*) into l_cnt from bd_history
         where bill_id = p_bill_id and source = usage_source(p_bill_id) and bill_amount is not null;
        return case when l_cnt > 0 then usage_source(p_bill_id) end;
    end payment_source;

    ----------------------------------------------------------------------------
    function classify_payments(p_bill_id in number) return t_months
    is
        l_src    varchar2(20) := payment_source(p_bill_id);
        l_res    t_months := t_months();
        l_latest date;
        l_m      t_month;
    begin
        if l_src is null then
            return l_res;
        end if;
        select max(period) into l_latest
          from bd_history
         where bill_id = p_bill_id and source = l_src
           and (l_src = 'payment-panel' or bill_amount is not null);

        for r in (select period, label_printed, units, bill_amount, payment_amount, pay_date
                    from bd_history
                   where bill_id = p_bill_id and source = l_src
                     and (l_src = 'payment-panel' or bill_amount is not null)
                   order by period nulls first, seq)
        loop
            l_m := null;
            l_m.period         := r.period;
            l_m.label          := r.label_printed;
            l_m.units          := r.units;
            l_m.bill_amount    := r.bill_amount;
            l_m.payment_amount := r.payment_amount;
            l_m.pay_date       := r.pay_date;
            l_m.is_current     := 'N';
            l_m.pay_status :=
                case
                    when r.bill_amount is null                               then 'NO_BILL'
                    when r.bill_amount <= 0                                  then 'CREDIT'
                    when nvl(r.payment_amount, 0) > r.bill_amount + c_pay_tolerance then 'OVERPAID'
                    when nvl(r.payment_amount, 0) >= r.bill_amount - c_pay_tolerance then 'PAID'
                    when nvl(r.payment_amount, 0) > 0                        then 'PARTIAL'
                    when r.period = l_latest                                 then 'LATEST_UNPAID'
                    else 'UNPAID'
                end;
            l_res.extend;
            l_res(l_res.count) := l_m;
        end loop;
        return l_res;
    end classify_payments;

    ----------------------------------------------------------------------------
    function effective_rate(p_bill_id in number) return number
    is
        l_cb number := l1_num(p_bill_id, '$.current_bill');
        l_u  number := l1_num(p_bill_id, '$.units_consumed');
    begin
        if l_cb is null or l_u is null or l_u <= 0 then
            return null;
        end if;
        return l_cb / l_u;
    end effective_rate;

    ----------------------------------------------------------------------------
    function months_json(p_months in t_months) return clob
    is
        l_arr json_array_t := json_array_t();
        l_o   json_object_t;
    begin
        for i in 1 .. p_months.count loop
            l_o := json_object_t();
            l_o.put('period', bd_parse.period_to_text(p_months(i).period));
            l_o.put('label', p_months(i).label);
            l_o.put('units', p_months(i).units);
            l_o.put('bill_amount', p_months(i).bill_amount);
            l_o.put('payment_amount', p_months(i).payment_amount);
            if p_months(i).pay_date is not null then
                l_o.put('pay_date', bd_parse.date_to_text(p_months(i).pay_date));
            end if;
            l_o.put('is_current', nvl(p_months(i).is_current, 'N'));
            if p_months(i).pay_status is not null then
                l_o.put('pay_status', p_months(i).pay_status);
            end if;
            l_arr.append(l_o);
        end loop;
        return l_arr.to_clob;
    end months_json;

    ----------------------------------------------------------------------------
    function stats_json(p_stats in t_stats) return clob
    is
        l_o json_object_t := json_object_t();
    begin
        l_o.put('month_count', p_stats.month_cnt);
        l_o.put('units_count', p_stats.units_cnt);
        l_o.put('sum_units', p_stats.sum_units);
        l_o.put('avg_units', round(p_stats.avg_units, 4));
        l_o.put('max_units', p_stats.max_units);
        l_o.put('max_periods', p_stats.max_periods);
        l_o.put('min_units', p_stats.min_units);
        l_o.put('min_periods', p_stats.min_periods);
        l_o.put('negative_count', p_stats.negative_cnt);
        l_o.put('first_period', bd_parse.period_to_text(p_stats.first_period));
        l_o.put('last_period', bd_parse.period_to_text(p_stats.last_period));
        return l_o.to_clob;
    end stats_json;

    ----------------------------------------------------------------------------
    function forecast_json(p_fc in t_forecast) return clob
    is
        l_o json_object_t := json_object_t();
    begin
        l_o.put('method', p_fc.method);
        l_o.put('target_period', bd_parse.period_to_text(p_fc.target_period));
        l_o.put('forecast_units', p_fc.forecast_units);
        l_o.put('raw_value', round(p_fc.raw_value, 4));
        l_o.put('base_period', bd_parse.period_to_text(p_fc.base_period));
        l_o.put('base_units', p_fc.base_units);
        l_o.put('ratio_periods', p_fc.ratio_periods);
        l_o.put('ratio_num', p_fc.ratio_num);
        l_o.put('ratio_den', p_fc.ratio_den);
        l_o.put('ratio', round(p_fc.ratio, 6));
        l_o.put('avg3', round(p_fc.avg3, 4));
        l_o.put('avg3_periods', p_fc.avg3_periods);
        l_o.put('avg3_units', p_fc.avg3_units);
        l_o.put('fallback_reason', p_fc.fallback_reason);
        return l_o.to_clob;
    end forecast_json;

end bd_analytics;
/
