create or replace package body bd_extract
as
    g_flags   json_array_t;          -- extract flags of the current persist
    g_pass_no number;

    ----------------------------------------------------------------------------
    -- JSON helpers (NULL-safe)
    ----------------------------------------------------------------------------
    function has_val(p_obj in json_object_t, p_key in varchar2) return boolean is
    begin
        return p_obj is not null and p_obj.has(p_key) and not p_obj.get(p_key).is_null;
    end has_val;

    function js(p_obj in json_object_t, p_key in varchar2) return varchar2 is
        l_e json_element_t;
    begin
        if not has_val(p_obj, p_key) then
            return null;
        end if;
        l_e := p_obj.get(p_key);
        if l_e.is_string then
            return substr(p_obj.get_string(p_key), 1, 4000);
        elsif l_e.is_number then
            return to_char(p_obj.get_number(p_key), 'TM9', 'NLS_NUMERIC_CHARACTERS=''.,''');
        end if;
        return substr(l_e.to_string, 1, 4000);
    end js;

    function jn(p_obj in json_object_t, p_key in varchar2) return number is
        l_e json_element_t;
    begin
        if not has_val(p_obj, p_key) then
            return null;
        end if;
        l_e := p_obj.get(p_key);
        if l_e.is_number then
            return p_obj.get_number(p_key);
        elsif l_e.is_string then
            return bd_parse.to_amount(p_obj.get_string(p_key));
        end if;
        return null;
    end jn;

    function jb(p_obj in json_object_t, p_key in varchar2) return boolean is
    begin
        if has_val(p_obj, p_key) and p_obj.get(p_key).is_boolean then
            return p_obj.get_boolean(p_key);
        end if;
        return null;
    end jb;

    function jo(p_obj in json_object_t, p_key in varchar2) return json_object_t is
    begin
        if has_val(p_obj, p_key) and p_obj.get(p_key).is_object then
            return p_obj.get_object(p_key);
        end if;
        return null;
    end jo;

    function ja(p_obj in json_object_t, p_key in varchar2) return json_array_t is
    begin
        if has_val(p_obj, p_key) and p_obj.get(p_key).is_array then
            return p_obj.get_array(p_key);
        end if;
        return json_array_t();
    end ja;

    function item(p_arr in json_array_t, p_i in pls_integer) return json_object_t is
    begin
        if p_arr.get(p_i).is_object then
            return treat(p_arr.get(p_i) as json_object_t);
        end if;
        return null;
    end item;

    function numtxt(p_n in number) return varchar2 is
    begin
        return to_char(p_n, 'TM9', 'NLS_NUMERIC_CHARACTERS=''.,''');
    end numtxt;

    function conf(p_text in varchar2) return varchar2 is
    begin
        return case when lower(p_text) in ('high', 'medium', 'low') then lower(p_text) end;
    end conf;

    procedure add_flag(p_path in varchar2, p_flag in varchar2) is
        l_o json_object_t := json_object_t();
    begin
        if p_flag is null then
            return;
        end if;
        l_o.put('path', p_path);
        l_o.put('flag', substr(p_flag, 1, 1000));
        g_flags.append(l_o);
    end add_flag;

    ----------------------------------------------------------------------------
    -- printed-text re-parsing (text authoritative, model value fallback)
    ----------------------------------------------------------------------------
    function printed_number(p_text in varchar2, p_age_suffix in varchar2 default 'N') return number
    is
        l_t varchar2(4000) := trim(p_text);
    begin
        if l_t is null then
            return null;
        end if;
        l_t := regexp_replace(l_t, '\s*(kwh|kw|units|unit)\.?\s*$', '', 1, 1, 'i');
        if p_age_suffix = 'Y' and regexp_like(l_t, '^.*[0-9](\s*CR)?\s*/\s*[0-9]+\s*$', 'i') then
            l_t := regexp_replace(l_t, '\s*/\s*[0-9]+\s*$', '');
        end if;
        return bd_parse.to_amount(l_t);
    end printed_number;

    function resolve_num(
        p_path   in varchar2,
        p_text   in varchar2,
        p_model  in number,
        o_flag   out varchar2,
        p_age    in varchar2 default 'N',
        p_abs    in boolean  default false      -- compare magnitudes (subsidies)
    ) return number
    is
        l_p number;
    begin
        o_flag := null;
        if trim(p_text) is null then
            if p_model is not null then
                o_flag := 'no printed text; model value ' || numtxt(p_model) || ' used';
            end if;
            add_flag(p_path, o_flag);
            return p_model;
        end if;
        l_p := printed_number(p_text, p_age);
        if l_p is null then
            if p_model is not null then
                o_flag := 'printed text "' || p_text || '" is not a number; model value ' || numtxt(p_model) || ' used';
            end if;
        elsif p_model is null then
            o_flag := 'model value null; printed text "' || p_text || '" parsed as ' || numtxt(l_p);
        elsif (p_abs and abs(l_p) <> abs(p_model)) or (not p_abs and l_p <> p_model) then
            o_flag := 'model value ' || numtxt(p_model) || ' differs from printed "' || p_text
                      || '"; printed value ' || numtxt(l_p) || ' used';
        elsif p_age = 'Y' and regexp_like(p_text, '/\s*[0-9]+\s*$') then
            o_flag := 'age suffix ignored: "' || p_text || '" -> ' || numtxt(l_p) || ' (design decision 6)';
        end if;
        add_flag(p_path, o_flag);
        return coalesce(l_p, p_model);
    end resolve_num;

    function iso_date(p_text in varchar2) return date is
    begin
        if regexp_like(p_text, '^\d{4}-\d{2}-\d{2}$') then
            return to_date(p_text, 'YYYY-MM-DD');
        end if;
        return null;
    exception
        when others then return null;
    end iso_date;

    function iso_period(p_text in varchar2) return date is
    begin
        if regexp_like(p_text, '^\d{4}-\d{2}$') then
            return to_date(p_text || '-01', 'YYYY-MM-DD');
        end if;
        return null;
    exception
        when others then return null;
    end iso_period;

    function resolve_date(
        p_path in varchar2, p_text in varchar2, p_model in varchar2,
        p_period in boolean, o_flag out varchar2
    ) return date
    is
        l_p date;
        l_m date := case when p_period then iso_period(p_model) else iso_date(p_model) end;
        l_f varchar2(10) := case when p_period then 'YYYY-MM' else 'YYYY-MM-DD' end;
    begin
        o_flag := null;
        l_p := case when p_period then bd_parse.to_period(p_text) else bd_parse.to_date_any(p_text) end;
        if l_p is null then
            if l_m is not null and trim(p_text) is not null then
                o_flag := 'printed text "' || p_text || '" not parsed; model value ' || p_model || ' used';
            elsif l_m is not null then
                o_flag := 'no printed text; model value ' || p_model || ' used';
            elsif p_model is not null then
                o_flag := 'model value "' || p_model || '" is not ' || l_f;
            end if;
        elsif l_m is null and p_model is not null then
            o_flag := 'model value "' || p_model || '" is not ' || l_f || '; printed "' || p_text || '" used';
        elsif l_m is not null and l_m <> l_p then
            o_flag := 'model value ' || p_model || ' differs from printed "' || p_text || '"; printed value '
                      || to_char(l_p, l_f) || ' used';
        end if;
        add_flag(p_path, o_flag);
        return coalesce(l_p, l_m);
    end resolve_date;

    -- last date-like token in a window text ("Till 14-Jul-26-16-Jul-26" -> 16-Jul-26)
    function window_date(p_text in varchar2) return date
    is
        l_tok  varchar2(100);
        l_last varchar2(100);
        l_i    pls_integer := 1;
    begin
        loop
            l_tok := regexp_substr(p_text, '[0-9]{1,2}[-/ .]([A-Za-z]{3,9}|[0-9]{1,2})[-/ .][0-9]{2,4}', 1, l_i);
            exit when l_tok is null or l_i > 10;
            l_last := l_tok;
            l_i := l_i + 1;
        end loop;
        return bd_parse.to_date_any(l_last);
    end window_date;

    ----------------------------------------------------------------------------
    procedure delete_rows(p_bill_id in number) is
    begin
        delete from bd_field          where bill_id = p_bill_id;
        delete from bd_meter_register where bill_id = p_bill_id;
        delete from bd_charge_line    where bill_id = p_bill_id;
        delete from bd_tax_line       where bill_id = p_bill_id;
        delete from bd_history        where bill_id = p_bill_id;
        delete from bd_late_tier      where bill_id = p_bill_id;
        delete from bd_fpa_ref        where bill_id = p_bill_id;
    end delete_rows;

    ----------------------------------------------------------------------------
    -- scalar fields
    ----------------------------------------------------------------------------
    procedure persist_fields(p_bill_id in number, p_root in json_object_t, o_bill_month out date, o_provider out varchar2)
    is
        type t_names is table of varchar2(60);
        l_names t_names := t_names(
            'provider', 'tariff', 'sanctioned_load_kw', 'bill_month', 'reading_date', 'issue_date', 'due_date',
            'previous_reading', 'current_reading', 'units_consumed', 'total_charges', 'total_taxes',
            'current_bill', 'arrears', 'payable_within_due_date', 'payable_after_due_date');
        l_fields json_object_t := jo(p_root, 'fields');
        l_f      json_object_t;
        l_name   varchar2(60);
        l_path   varchar2(100);
        l_text   varchar2(4000);
        l_model  varchar2(4000);
        l_num    number;
        l_date   date;
        l_vtext  varchar2(4000);
        l_flag   varchar2(4000);
        l_evid   varchar2(4000);
        l_row    bd_field%rowtype;
    begin
        for i in 1 .. l_names.count loop
            l_name := l_names(i);
            l_path := 'fields.' || l_name;
            l_f    := jo(l_fields, l_name);
            l_text := js(l_f, 'printed_text');
            l_model := js(l_f, 'value');
            l_num := null; l_date := null; l_flag := null;
            case
                when l_name = 'provider' then
                    l_vtext := upper(l_model);
                    if l_vtext = 'K-ELECTRIC' or l_vtext = 'KESC' then
                        l_vtext := 'KE';
                    end if;
                    if l_vtext not in ('KE', 'LESCO', 'IESCO') then
                        l_flag := 'provider "' || l_model || '" not recognised';
                        add_flag(l_path, l_flag);
                        l_vtext := null;
                    end if;
                    o_provider := l_vtext;
                when l_name = 'tariff' then
                    l_vtext := coalesce(l_model, l_text);
                    if l_model is not null and l_text is not null and l_model <> l_text then
                        l_flag := 'model value "' || l_model || '" differs from printed "' || l_text || '"; model value kept';
                        add_flag(l_path, l_flag);
                    end if;
                when l_name = 'bill_month' then
                    l_date  := resolve_date(l_path, l_text, l_model, true, l_flag);
                    l_vtext := l_text;
                    o_bill_month := l_date;
                when l_name in ('reading_date', 'issue_date', 'due_date') then
                    l_date  := resolve_date(l_path, l_text, l_model, false, l_flag);
                    l_vtext := l_text;
                else
                    l_num   := resolve_num(l_path, l_text, jn(l_f, 'value'), l_flag,
                                           p_age => case when l_name = 'arrears' then 'Y' else 'N' end);
                    l_vtext := l_text;
            end case;
            l_evid := js(l_f, 'evidence');
            if js(l_f, 'null_reason') is not null then
                l_evid := l_evid || ' [null: ' || js(l_f, 'null_reason') || ']';
            end if;
            l_row := null;
            l_row.bill_id := p_bill_id;      l_row.field_name := l_name;
            l_row.value_text := l_vtext;     l_row.value_num := l_num;     l_row.value_date := l_date;
            l_row.evidence := substr(l_evid, 1, 4000);
            l_row.confidence := conf(js(l_f, 'confidence'));
            l_row.flag := l_flag;            l_row.source_pass := g_pass_no;
            insert into bd_field values l_row;
        end loop;
    end persist_fields;

    ----------------------------------------------------------------------------
    procedure persist_registers(p_bill_id in number, p_root in json_object_t)
    is
        l_arr json_array_t := ja(p_root, 'meter_registers');
        l_o   json_object_t;
        l_p   varchar2(100);
        l_fl  varchar2(4000);
        l_prev number; l_cur number; l_units number;
        l_row bd_meter_register%rowtype;
    begin
        for i in 0 .. l_arr.get_size - 1 loop
            l_o := item(l_arr, i);
            continue when l_o is null;
            l_p := 'meter_registers[' || i || ']';
            l_prev  := resolve_num(l_p || '.previous', js(l_o, 'previous_text'), jn(l_o, 'previous'), l_fl);
            l_cur   := resolve_num(l_p || '.current',  js(l_o, 'current_text'),  jn(l_o, 'current'),  l_fl);
            l_units := resolve_num(l_p || '.units',    js(l_o, 'units_text'),    jn(l_o, 'units'),    l_fl);
            l_row := null;
            l_row.bill_id := p_bill_id;  l_row.seq := i + 1;
            l_row.register_name := substr(js(l_o, 'name'), 1, 200);
            l_row.previous_reading := l_prev;  l_row.current_reading := l_cur;
            l_row.mf := jn(l_o, 'mf');  l_row.units := l_units;  l_row.mdi := jn(l_o, 'mdi');
            l_row.evidence := substr(js(l_o, 'name') || ': ' || js(l_o, 'previous_text') || ' -> '
                                     || js(l_o, 'current_text') || ' = ' || js(l_o, 'units_text')
                                     || ' [' || js(l_o, 'confidence') || ']', 1, 4000);
            insert into bd_meter_register values l_row;
        end loop;
    end persist_registers;

    ----------------------------------------------------------------------------
    procedure persist_lines(p_bill_id in number, p_root in json_object_t, p_fpa_month in date)
    is
        l_arr   json_array_t;
        l_o     json_object_t;
        l_p     varchar2(100);
        l_fl    varchar2(4000);
        l_type  varchar2(30);
        l_label varchar2(400);
        l_amt   number;
        l_inc   varchar2(1);
        l_ref   date;
        l_crow  bd_charge_line%rowtype;
        l_trow  bd_tax_line%rowtype;
    begin
        -- charges
        l_arr := ja(p_root, 'charge_lines');
        for i in 0 .. l_arr.get_size - 1 loop
            l_o := item(l_arr, i);
            continue when l_o is null;
            l_p     := 'charge_lines[' || i || ']';
            l_type  := lower(js(l_o, 'type'));
            if l_type not in ('energy','fixed','fpa','quarterly_adjustment','surcharge','meter_rent','subsidy','other')
               or l_type is null then
                add_flag(l_p, 'charge type "' || l_type || '" not allowed; stored as other');
                l_type := 'other';
            end if;
            l_label := substr(js(l_o, 'printed_label'), 1, 400);
            l_amt   := resolve_num(l_p || '.amount', js(l_o, 'amount_text'), jn(l_o, 'amount'), l_fl,
                                   p_abs => l_type = 'subsidy');
            if l_type = 'subsidy' and l_amt > 0 then
                l_amt := -l_amt;                        -- subsidies are always negative
            end if;
            l_inc := 'Y';
            if l_amt is null or l_amt = 0 then
                l_inc := 'N';                           -- blank / zero line: not in Level 1
            elsif lower(l_label) like '%net metering benefit%' or lower(l_label) like 'units consumed%' then
                l_inc := 'N';
                add_flag(l_p, '"' || l_label || '" is not a charge (design decision 4 / LESCO units); excluded from Level 1');
            end if;
            l_ref := null;
            if l_type = 'fpa' then
                l_ref := bd_parse.to_period(regexp_substr(l_label, '[A-Za-z]{3,9}[- ]?[0-9]{2,4}\s*$'));
                l_ref := coalesce(l_ref, p_fpa_month);
            end if;
            l_crow := null;
            l_crow.bill_id := p_bill_id;  l_crow.seq := i + 1;  l_crow.printed_label := l_label;
            l_crow.section := substr(js(l_o, 'section'), 1, 200);  l_crow.line_type := l_type;
            l_crow.amount_text := substr(js(l_o, 'amount_text'), 1, 100);  l_crow.amount := l_amt;
            l_crow.units := jn(l_o, 'units');  l_crow.rate := jn(l_o, 'rate');  l_crow.ref_period := l_ref;
            l_crow.evidence := substr(js(l_o, 'section') || ' > ' || l_label || ': '
                                      || nvl(js(l_o, 'amount_text'), '(blank)')
                                      || ' [' || js(l_o, 'confidence') || ']', 1, 4000);
            l_crow.include_in_l1 := l_inc;
            insert into bd_charge_line values l_crow;
        end loop;

        -- Net Metering Benefit lives in summary_lines (design decision 4: not a
        -- charge). Keep it as a non-Level-1 charge line (include_in_l1 = N) so
        -- BD_QA (Q1 / Q11) can quote it, unless a charge line already holds it.
        l_arr := ja(p_root, 'summary_lines');
        for i in 0 .. l_arr.get_size - 1 loop
            l_o := item(l_arr, i);
            continue when l_o is null;
            continue when lower(js(l_o, 'kind')) <> 'net_metering_benefit';
            declare
                l_dup number;
            begin
                select count(*) into l_dup from bd_charge_line
                 where bill_id = p_bill_id and lower(printed_label) like '%net metering%';
                continue when l_dup > 0;
            end;
            l_p     := 'summary_lines[' || i || ']';
            l_label := substr(js(l_o, 'printed_label'), 1, 400);
            l_amt   := resolve_num(l_p || '.amount', js(l_o, 'amount_text'), jn(l_o, 'amount'), l_fl);
            continue when l_amt is null;
            l_crow := null;
            l_crow.bill_id := p_bill_id;  l_crow.seq := 900 + i;  l_crow.printed_label := l_label;
            l_crow.section := 'summary_lines';  l_crow.line_type := 'other';
            l_crow.amount_text := substr(js(l_o, 'amount_text'), 1, 100);  l_crow.amount := l_amt;
            l_crow.evidence := substr('summary_lines > ' || l_label || ': '
                                      || nvl(js(l_o, 'amount_text'), '(blank)')
                                      || ' [' || js(l_o, 'confidence') || '] (not a charge)', 1, 4000);
            l_crow.include_in_l1 := 'N';
            insert into bd_charge_line values l_crow;
        end loop;

        -- taxes
        l_arr := ja(p_root, 'tax_lines');
        for i in 0 .. l_arr.get_size - 1 loop
            l_o := item(l_arr, i);
            continue when l_o is null;
            l_p    := 'tax_lines[' || i || ']';
            l_type := lower(js(l_o, 'type'));
            if l_type not in ('gst','electricity_duty','income_tax','municipal_tax','other_tax') or l_type is null then
                add_flag(l_p, 'tax type "' || l_type || '" not allowed; stored as other_tax');
                l_type := 'other_tax';
            end if;
            l_label := substr(js(l_o, 'printed_label'), 1, 400);
            l_amt   := resolve_num(l_p || '.amount', js(l_o, 'amount_text'), jn(l_o, 'amount'), l_fl);
            l_trow := null;
            l_trow.bill_id := p_bill_id;  l_trow.seq := i + 1;  l_trow.printed_label := l_label;
            l_trow.section := substr(js(l_o, 'section'), 1, 200);  l_trow.line_type := l_type;
            l_trow.amount_text := substr(js(l_o, 'amount_text'), 1, 100);  l_trow.amount := l_amt;
            l_trow.rate_text := regexp_substr(l_label, '[0-9.]+\s*%');
            l_trow.evidence := substr(js(l_o, 'section') || ' > ' || l_label || ': '
                                      || nvl(js(l_o, 'amount_text'), '(blank)')
                                      || ' [' || js(l_o, 'confidence') || ']', 1, 4000);
            l_trow.include_in_l1 := case when l_amt is null or l_amt = 0 then 'N' else 'Y' end;
            insert into bd_tax_line values l_trow;
        end loop;
    end persist_lines;

    ----------------------------------------------------------------------------
    procedure persist_history(p_bill_id in number, p_root in json_object_t, p_family in varchar2, p_bill_month in date)
    is
        l_arr    json_array_t := ja(p_root, 'history');
        l_o      json_object_t;
        l_p      varchar2(100);
        l_fl     varchar2(4000);
        l_src    varchar2(20);
        l_n      pls_integer := l_arr.get_size;
        l_label  varchar2(100);
        l_mp     date;
        l_lp     date;
        l_exp    date;
        l_lm     pls_integer;
        l_period date;
        l_units  number; l_bill number; l_pay number;
        l_row    bd_history%rowtype;
    begin
        l_src := case js(p_root, 'history_source')
                     when 'bar_chart' then 'bar-chart'
                     when 'table'     then 'table'
                     else case when p_family = 'A' then 'bar-chart' else 'table' end
                 end;
        for i in 0 .. l_n - 1 loop
            l_o := item(l_arr, i);
            continue when l_o is null;
            l_p     := 'history[' || i || ']';
            l_label := substr(js(l_o, 'month_label_as_printed'), 1, 100);
            l_mp    := iso_period(js(l_o, 'period'));
            l_period := null;
            if l_src = 'bar-chart' then
                -- bar labels carry no year: position from the end anchors on bill_month
                l_exp := case when p_bill_month is not null then add_months(p_bill_month, i + 1 - l_n) end;
                l_lm  := bd_parse.month_no(regexp_substr(l_label, '[A-Za-z]+'));
                if l_exp is not null and l_lm = extract(month from l_exp) then
                    l_period := l_exp;
                    if l_mp is null or l_mp <> l_exp then
                        add_flag(l_p || '.period', 'bar "' || l_label || '": model period '
                                 || nvl(js(l_o, 'period'), 'null') || ' -> ' || to_char(l_exp, 'YYYY-MM')
                                 || ' (year from bill_month and bar position)');
                    end if;
                else
                    l_period := l_mp;
                    if l_lm is not null and l_mp is not null and l_lm <> extract(month from l_mp) then
                        add_flag(l_p || '.period', 'bar label "' || l_label || '" does not match model period '
                                 || js(l_o, 'period'));
                    elsif l_exp is not null then
                        add_flag(l_p || '.period', 'bar "' || l_label || '" not at the expected position for bill month '
                                 || to_char(p_bill_month, 'YYYY-MM'));
                    end if;
                end if;
            else
                l_lp := bd_parse.to_period(l_label);
                l_period := coalesce(l_lp, l_mp);
                if l_lp is not null and l_mp is not null and l_lp <> l_mp then
                    add_flag(l_p || '.period', 'model period ' || js(l_o, 'period') || ' differs from label "'
                             || l_label || '"; label used');
                elsif l_lp is null and l_mp is null then
                    add_flag(l_p || '.period', 'month label "' || l_label || '" unreadable');
                end if;
            end if;
            l_units := resolve_num(l_p || '.units',   js(l_o, 'units_text'),   jn(l_o, 'units'),          l_fl);
            l_bill  := resolve_num(l_p || '.bill',    js(l_o, 'bill_text'),    jn(l_o, 'bill_amount'),    l_fl);
            l_pay   := resolve_num(l_p || '.payment', js(l_o, 'payment_text'), jn(l_o, 'payment_amount'), l_fl);
            l_row := null;
            l_row.bill_id := p_bill_id;  l_row.source := l_src;  l_row.seq := i + 1;
            l_row.period := l_period;  l_row.label_printed := l_label;  l_row.units := l_units;
            l_row.bill_amount := l_bill;  l_row.payment_amount := l_pay;
            l_row.status := substr(js(l_o, 'status'), 1, 30);
            l_row.evidence := substr(l_label || ': units ' || nvl(js(l_o, 'units_text'), '-')
                           || case when js(l_o, 'bill_text') is not null then ', bill ' || js(l_o, 'bill_text') end
                           || case when js(l_o, 'payment_text') is not null then ', payment ' || js(l_o, 'payment_text') end
                           || case when js(l_o, 'adjustment_text') is not null then ', adj ' || js(l_o, 'adjustment_text') end
                           || case when js(l_o, 'is_current_month') = 'true' then ' (current month)' end
                           || ' [' || js(l_o, 'confidence') || ']', 1, 4000);
            insert into bd_history values l_row;
        end loop;

        -- KE Billing & Payment History panel
        l_arr := ja(p_root, 'payments');
        for i in 0 .. l_arr.get_size - 1 loop
            l_o := item(l_arr, i);
            continue when l_o is null;
            l_p     := 'payments[' || i || ']';
            l_label := substr(js(l_o, 'month_label_as_printed'), 1, 100);
            l_lp    := bd_parse.to_period(l_label);
            l_mp    := iso_period(js(l_o, 'period'));
            if l_lp is not null and l_mp is not null and l_lp <> l_mp then
                add_flag(l_p || '.period', 'model period ' || js(l_o, 'period') || ' differs from label "'
                         || l_label || '"; label used');
            end if;
            l_bill := resolve_num(l_p || '.billed',  js(l_o, 'billed_text'),  jn(l_o, 'billed_amount'),  l_fl);
            l_pay  := resolve_num(l_p || '.payment', js(l_o, 'payment_text'), jn(l_o, 'payment_amount'), l_fl);
            l_row := null;
            l_row.bill_id := p_bill_id;  l_row.source := 'payment-panel';  l_row.seq := i + 1;
            l_row.period := coalesce(l_lp, l_mp);  l_row.label_printed := l_label;
            l_row.bill_amount := l_bill;  l_row.payment_amount := l_pay;
            l_row.pay_date := bd_parse.to_date_any(js(l_o, 'pay_date_text'));
            l_row.pay_date_text := substr(js(l_o, 'pay_date_text'), 1, 100);
            l_row.evidence := substr('Billing & Payment History ' || l_label || ': billed ' || js(l_o, 'billed_text')
                           || ', paid ' || nvl(js(l_o, 'payment_text'), '-') || ' on ' || nvl(js(l_o, 'pay_date_text'), '-')
                           || ' [' || js(l_o, 'confidence') || ']', 1, 4000);
            insert into bd_history values l_row;
        end loop;
    end persist_history;

    ----------------------------------------------------------------------------
    procedure persist_late_fpa(p_bill_id in number, p_root in json_object_t, o_fpa_month out date)
    is
        l_late json_object_t := jo(p_root, 'late_payment');
        l_arr  json_array_t  := ja(l_late, 'tiers');
        l_o    json_object_t;
        l_p    varchar2(100);
        l_fl   varchar2(4000);
        l_fpa  json_object_t := jo(p_root, 'fpa_reference');
        l_amt  number;
        l_lrow bd_late_tier%rowtype;
        l_frow bd_fpa_ref%rowtype;
    begin
        for i in 0 .. l_arr.get_size - 1 loop
            l_o := item(l_arr, i);
            continue when l_o is null;
            l_p := 'late_payment.tiers[' || i || ']';
            l_lrow := null;
            l_lrow.bill_id := p_bill_id;  l_lrow.seq := i + 1;
            l_lrow.tier_label := substr(js(l_o, 'label'), 1, 400);
            l_lrow.surcharge_pct := bd_parse.to_amount(replace(js(l_o, 'rate_text'), '%'));
            l_lrow.surcharge_amount := resolve_num(l_p || '.surcharge', js(l_o, 'surcharge_text'),
                                                   jn(l_o, 'surcharge_amount'), l_fl);
            l_lrow.payable_amount := resolve_num(l_p || '.payable', js(l_o, 'payable_text'),
                                                 jn(l_o, 'payable_amount'), l_fl);
            l_lrow.date_text := substr(js(l_o, 'window_text'), 1, 200);
            l_lrow.tier_date := window_date(js(l_o, 'window_text'));
            l_lrow.evidence := substr(js(l_o, 'label') || ': surcharge ' || nvl(js(l_o, 'surcharge_text'), '-')
                           || ', payable ' || nvl(js(l_o, 'payable_text'), '-')
                           || ' [' || js(l_o, 'confidence') || ']', 1, 4000);
            insert into bd_late_tier values l_lrow;
        end loop;

        if l_fpa is not null
           and (nvl(js(l_fpa, 'source'), 'none') <> 'none'
                or coalesce(js(l_fpa, 'month'), js(l_fpa, 'amount_text'), js(l_fpa, 'amount')) is not null) then
            o_fpa_month := resolve_date('fpa_reference.month', js(l_fpa, 'month_text'), js(l_fpa, 'month'), true, l_fl);
            l_amt := resolve_num('fpa_reference.amount', js(l_fpa, 'amount_text'), jn(l_fpa, 'amount'), l_fl);
            l_frow := null;
            l_frow.bill_id := p_bill_id;  l_frow.seq := 1;  l_frow.ref_period := o_fpa_month;
            l_frow.units := jn(l_fpa, 'units');  l_frow.rate := jn(l_fpa, 'rate');  l_frow.amount := l_amt;
            l_frow.source_text := substr('source: ' || js(l_fpa, 'source') || '; month as printed: '
                                         || js(l_fpa, 'month_text'), 1, 4000);
            l_frow.source_text_translated := substr(js(l_fpa, 'source_text_translated'), 1, 4000);
            l_frow.evidence := substr(js(l_fpa, 'evidence') || ' [' || js(l_fpa, 'confidence') || ']', 1, 4000);
            insert into bd_fpa_ref values l_frow;
        end if;
    end persist_late_fpa;

    ----------------------------------------------------------------------------
    procedure persist_internal(p_bill_id in number, p_pass_no in number, p_root in json_object_t, p_extra_flags in json_array_t default null)
    is
        l_family   varchar2(1) := upper(js(p_root, 'layout_family'));
        l_bm       date;
        l_provider varchar2(10);
        l_fpa_m    date;
        l_q        json_object_t := coalesce(jo(p_root, 'image_quality'), json_object_t());
        l_flags    json_object_t := json_object_t();
        l_dummy    number;
        l_q_txt     clob;
        l_root_txt  clob;
        l_flags_txt clob;
    begin
        begin
            select bill_id into l_dummy from bd_bill where bill_id = p_bill_id for update;
        exception
            when no_data_found then
                bd_core.raise_bd('BD-00302', 'Bill ' || p_bill_id || ' not found');
        end;
        g_flags   := json_array_t();
        g_pass_no := p_pass_no;
        if p_extra_flags is not null then
            for i in 0 .. p_extra_flags.get_size - 1 loop
                g_flags.append(p_extra_flags.get(i));
            end loop;
        end if;
        if l_family not in ('A', 'B', 'C', 'D', 'E') then
            add_flag('layout_family', 'layout family "' || l_family || '" not recognised');
            l_family := null;
        end if;

        delete_rows(p_bill_id);
        persist_fields(p_bill_id, p_root, l_bm, l_provider);
        persist_registers(p_bill_id, p_root);
        persist_late_fpa(p_bill_id, p_root, l_fpa_m);
        persist_lines(p_bill_id, p_root, l_fpa_m);
        persist_history(p_bill_id, p_root, l_family, l_bm);

        -- quality summary
        l_q.put('layout_reason', js(p_root, 'layout_reason'));
        l_q.put('language_notes', js(p_root, 'language_notes'));
        if jb(p_root, 'handwriting_present') is not null then
            l_q.put('handwriting_present', jb(p_root, 'handwriting_present'));
        end if;
        if jb(p_root, 'stamps_present') is not null then
            l_q.put('stamps_present', jb(p_root, 'stamps_present'));
        end if;
        l_flags.put('pass_no', p_pass_no);
        l_flags.put('extract_flags', g_flags);
        l_q_txt     := l_q.to_clob;
        l_root_txt  := p_root.to_clob;
        l_flags_txt := l_flags.to_clob;

        update bd_bill
           set layout_family = l_family,
               provider      = coalesce(l_provider, provider_hint),
               quality_json  = l_q_txt,
               extract_json  = l_root_txt,
               flags_json    = l_flags_txt,
               status        = 'EXTRACTED',
               error_code    = null,
               error_message = null
         where bill_id = p_bill_id;
    end persist_internal;

    function parse_root(p_json in clob) return json_object_t is
    begin
        return json_object_t.parse(p_json);
    exception
        when others then
            bd_core.raise_bd('BD-00301', 'Tool input is not a JSON object: ' || substr(sqlerrm, 1, 200));
    end parse_root;

    ----------------------------------------------------------------------------
    procedure persist_tool_input(
        p_bill_id    in number,
        p_pass_no    in number default 1,
        p_tool_input in clob
    ) is
    begin
        persist_internal(p_bill_id, nvl(p_pass_no, 1), parse_root(p_tool_input));
    end persist_tool_input;

    ----------------------------------------------------------------------------
    -- merge_verify helpers
    ----------------------------------------------------------------------------
    function norm_path(p_path in varchar2) return varchar2 is
        l_p varchar2(400) := regexp_replace(trim(p_path), '^\$\.?', '');
    begin
        l_p := regexp_replace(l_p, '\[.*$', '');            -- history[3] -> history
        if l_p like 'fields.%' then
            return regexp_substr(l_p, '^fields\.[a-z_]+');   -- fields.x.value -> fields.x
        end if;
        return regexp_substr(l_p, '^[a-z_]+');               -- late_payment.tiers -> late_payment
    end norm_path;

    function get_sub(p_root in json_object_t, p_path in varchar2) return json_element_t is
        l_f json_object_t;
    begin
        if p_path like 'fields.%' then
            l_f := jo(p_root, 'fields');
            if l_f is not null and l_f.has(substr(p_path, 8)) then
                return l_f.get(substr(p_path, 8));
            end if;
            return null;
        end if;
        if p_root.has(p_path) then
            return p_root.get(p_path);
        end if;
        return null;
    end get_sub;

    procedure put_sub(p_root in out nocopy json_object_t, p_path in varchar2, p_val in json_element_t) is
        l_f json_object_t;
    begin
        if p_path like 'fields.%' then
            l_f := coalesce(jo(p_root, 'fields'), json_object_t());
            l_f.put(substr(p_path, 8), p_val);
            p_root.put('fields', l_f);
        else
            p_root.put(p_path, p_val);
        end if;
    end put_sub;

    -- value used for the agree / disagree decision
    function compare_key(p_path in varchar2, p_val in json_element_t) return clob is
        l_o json_object_t;
    begin
        if p_val is null then
            return null;
        end if;
        if p_path like 'fields.%' and p_val.is_object then
            l_o := treat(p_val as json_object_t);
            return js(l_o, 'value') || '|' || numtxt(printed_number(js(l_o, 'printed_text'),
                                                   case when p_path = 'fields.arrears' then 'Y' else 'N' end));
        end if;
        return p_val.to_clob;
    end compare_key;

    procedure merge_verify(
        p_bill_id          in number,
        p_pass2_tool_input in clob
    ) is
        l_base    clob;
        l_merged  json_object_t;
        l_p2      json_object_t := parse_root(p_pass2_tool_input);
        l_paths   json_array_t;
        l_path    varchar2(400);
        l_done    varchar2(4000) := ',';
        l_from2   varchar2(4000) := ',';
        l_notes   json_array_t := json_array_t();
        l_new     json_element_t;
        l_cand    json_object_t;
        l_old_f   pls_integer;
        l_new_f   pls_integer;
        l_note    varchar2(1000);
        l_fnotes  varchar2(4000) := ',';

        procedure note(p_path in varchar2, p_text in varchar2) is
            l_o json_object_t := json_object_t();
        begin
            l_o.put('path', p_path);
            l_o.put('flag', 'verify: ' || p_text);
            l_notes.append(l_o);
        end note;
    begin
        begin
            select extract_json into l_base from bd_bill where bill_id = p_bill_id;
        exception
            when no_data_found then
                bd_core.raise_bd('BD-00302', 'Bill ' || p_bill_id || ' not found');
        end;
        if l_base is null then
            bd_core.raise_bd('BD-00303', 'Bill ' || p_bill_id || ' has no pass-1 extraction to merge into');
        end if;
        l_merged := json_object_t.parse(l_base);
        l_paths  := ja(l_p2, 'reread_fields');
        if l_paths.get_size = 0 then
            note('reread_fields', 'pass 2 listed no re-read paths; nothing merged');
        end if;

        -- make sure the DB state is the pass-1 state before comparing
        persist_internal(p_bill_id, 1, l_merged);

        for i in 0 .. l_paths.get_size - 1 loop
            l_path := case when l_paths.get(i).is_string then norm_path(l_paths.get_string(i)) end;
            continue when l_path is null or instr(l_done, ',' || l_path || ',') > 0
                       or l_path in ('reread_fields', 'reading_notes');
            l_done := l_done || l_path || ',';
            l_new  := get_sub(l_p2, l_path);
            if l_new is null then
                note(l_path, 'path not present in pass 2; pass-1 value kept');
                continue;
            end if;

            l_cand := json_object_t.parse(l_merged.to_clob);
            put_sub(l_cand, l_path, l_new);

            if dbms_lob.compare(nvl(compare_key(l_path, get_sub(l_merged, l_path)), to_clob('~')),
                                nvl(compare_key(l_path, l_new), to_clob('~'))) = 0 then
                l_merged := l_cand;                   -- agree: take pass-2 confidence / evidence
                l_from2  := l_from2 || l_path || ',';
                note(l_path, 'pass 2 agrees with pass 1');
                persist_internal(p_bill_id, 1, l_merged);
                continue;
            end if;

            l_old_f := bd_validate.fail_count(p_bill_id, l_path);
            persist_internal(p_bill_id, 1, l_cand);
            l_new_f := bd_validate.fail_count(p_bill_id, l_path);

            if l_new_f = 0 then
                l_note   := 'pass 2 differs; its value passes the checks and is kept';
                l_merged := l_cand;
                l_from2  := l_from2 || l_path || ',';
            elsif l_old_f = 0 then
                l_note := 'pass 2 differs and fails ' || l_new_f || ' check(s); pass-1 value kept';
                persist_internal(p_bill_id, 1, l_merged);
            else
                l_note   := 'pass 1 and pass 2 differ and neither passes the checks; pass-2 printed value kept';
                l_merged := l_cand;
                l_from2  := l_from2 || l_path || ',';
            end if;
            note(l_path, l_note);
            if l_path like 'fields.%' then
                l_fnotes := l_fnotes || substr(l_path, 8) || '=' || l_note || ',';
            end if;
        end loop;

        -- final state: merged JSON, pass 2
        l_merged.put('reread_fields', l_paths);
        if js(l_p2, 'reading_notes') is not null then
            l_merged.put('reading_notes', js(l_p2, 'reading_notes'));
        end if;
        declare
            l_prev json_array_t := json_array_t();
        begin
            -- keep flags of pass 1 normalisation as well as merge notes
            persist_internal(p_bill_id, 1, l_merged);
            select json_query(flags_json, '$.extract_flags' returning clob) into l_base
              from bd_bill where bill_id = p_bill_id;
            l_prev := json_array_t.parse(nvl(l_base, '[]'));
            for i in 0 .. l_notes.get_size - 1 loop
                l_prev.append(l_notes.get(i));
            end loop;
            g_flags := l_prev;
        end;
        declare
            l_fo   json_object_t := json_object_t();
            l_text clob;
        begin
            l_fo.put('pass_no', 2);
            l_fo.put('extract_flags', g_flags);
            l_text := l_fo.to_clob;
            update bd_bill set flags_json = l_text where bill_id = p_bill_id;
        end;

        -- field provenance
        update bd_field
           set source_pass = case when instr(l_from2, ',fields.' || field_name || ',') > 0 then 2 else 1 end,
               flag = case
                          when instr(l_fnotes, ',' || field_name || '=') > 0 then
                              substr(flag || case when flag is not null then '; ' end || 'verify: '
                                     || regexp_substr(l_fnotes, ',' || field_name || '=([^,]*)', 1, 1, null, 1), 1, 4000)
                          else flag
                      end
         where bill_id = p_bill_id;
    end merge_verify;

end bd_extract;
/
