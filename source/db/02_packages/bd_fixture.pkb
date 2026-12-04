create or replace package body bd_fixture
as
    ----------------------------------------------------------------------------
    function n(p_o in json_object_t, p_key in varchar2) return number
    is
    begin
        if p_o is null or not p_o.has(p_key) or p_o.get(p_key).is_null then
            return null;
        end if;
        return p_o.get_number(p_key);
    end n;

    function s(p_o in json_object_t, p_key in varchar2) return varchar2
    is
    begin
        if p_o is null or not p_o.has(p_key) or p_o.get(p_key).is_null then
            return null;
        end if;
        if p_o.get(p_key).is_string then
            return p_o.get_string(p_key);
        end if;
        return p_o.get(p_key).to_string;
    end s;

    function d(p_text in varchar2) return date
    is
    begin
        return bd_parse.to_date_any(p_text);
    end d;

    function per(p_text in varchar2) return date
    is
    begin
        return bd_parse.to_period(p_text);
    end per;

    function obj(p_o in json_object_t, p_key in varchar2) return json_object_t
    is
    begin
        if p_o is null or not p_o.has(p_key) or not p_o.get(p_key).is_object then
            return null;
        end if;
        return p_o.get_object(p_key);
    end obj;

    function arr(p_o in json_object_t, p_key in varchar2) return json_array_t
    is
    begin
        if p_o is null or not p_o.has(p_key) or not p_o.get(p_key).is_array then
            return json_array_t();
        end if;
        return p_o.get_array(p_key);
    end arr;

    function amount_text(p_n in number) return varchar2
    is
    begin
        return to_char(p_n, 'TM9', 'NLS_NUMERIC_CHARACTERS=''.,''');
    end amount_text;

    ----------------------------------------------------------------------------
    function bill_id_of(p_bill_code in varchar2) return number
    is
        l_id number;
    begin
        select max(bill_id) into l_id from bd_bill where bill_code = c_prefix || p_bill_code;
        return l_id;
    end bill_id_of;

    procedure delete_all
    is
    begin
        delete from bd_bill where bill_code like c_prefix || '%';
    end delete_all;

    ----------------------------------------------------------------------------
    function charge_label(p_provider in varchar2, p_type in varchar2, p_ref in date) return varchar2
    is
    begin
        if p_provider = 'KE' then
            return case p_type
                       when 'fixed'                then 'Fixed Charges'
                       when 'energy'               then 'Variable Charges'
                       when 'quarterly_adjustment' then 'Uniform Quarterly Adjustment'
                       when 'fpa'                  then 'FCA :' || to_char(p_ref, 'Mon-YY', 'NLS_DATE_LANGUAGE=ENGLISH')
                       when 'surcharge'            then 'Additional Surcharge (PHL)'
                       else initcap(replace(p_type, '_', ' '))
                   end;
        end if;
        return case p_type
                   when 'energy'  then 'Total Electricity Charges'
                   when 'subsidy' then 'Subsidies'
                   when 'fpa'     then 'Total FPA'
                   else initcap(replace(p_type, '_', ' '))
               end;
    end charge_label;

    function tax_label(p_provider in varchar2, p_type in varchar2) return varchar2
    is
    begin
        return case p_type
                   when 'gst'              then 'Sales Tax'
                   when 'electricity_duty' then 'Electricity Duty'
                   when 'income_tax'       then 'Income Tax'
                   when 'municipal_tax'    then case when p_provider = 'KE' then 'MUCT (KMC)' else 'Municipal Tax' end
                   else 'Other Tax'
               end;
    end tax_label;

    ----------------------------------------------------------------------------
    function load(p_bill_code in varchar2, p_fixture_json in clob) return number
    is
        l_fx        json_object_t := json_object_t.parse(p_fixture_json);
        l_l1        json_object_t := obj(l_fx, 'level1');
        l_conf      json_object_t := obj(l_fx, '_confidence');
        l_fpa       json_object_t := obj(l_fx, 'fpa_reference');
        l_keys      json_key_list;
        l_a         json_array_t;
        l_o         json_object_t;
        l_bill_id   number;
        l_provider  varchar2(10);
        l_family    varchar2(1);
        l_hsrc      varchar2(20);
        l_notes     varchar2(32767);
        l_evid      varchar2(32767);
        l_ctype     varchar2(30);
        l_epct      number;
        l_tpct      number;
        l_nmb_txt   varchar2(100);
        l_nmb       number;
        l_ntbp      boolean := false;
        l_fpa_per   date;
        l_seq       pls_integer;
        l_type      varchar2(30);
        l_label     varchar2(400);
        l_ext       json_object_t := json_object_t();
        l_tmp       json_object_t;
        l_tmp_a     json_array_t;
        l_slash     pls_integer;
        l_key       varchar2(100);
        l_el        json_element_t;
        v_t1        varchar2(4000);
        v_t2        varchar2(4000);
        v_n1        number;
        v_n2        number;
        v_n3        number;
        v_n4        number;
        v_d1        date;
        v_d2        date;
        l_l1_clob   clob;
        l_ext_clob  clob;
    begin
        if l_l1 is null then
            bd_core.raise_bd('BD-00501', 'fixture ' || p_bill_code || ' has no level1 object');
        end if;
        l_provider := s(l_l1, 'provider');
        l_family   := s(l_fx, 'layout_family');
        l_hsrc     := case when l_provider = 'KE' or l_family = 'A' then 'bar-chart' else 'table' end;
        l_fpa_per  := per(s(l_fpa, 'month'));

        -- text the fixture keeps in notes/evidence only
        l_a := arr(l_fx, '_notes');
        for i in 0 .. l_a.get_size - 1 loop
            l_notes := substr(l_notes || ' ' || l_a.get(i).to_string, 1, 32000);
        end loop;
        l_a := arr(l_fx, 'net_metering_evidence');
        for i in 0 .. l_a.get_size - 1 loop
            l_evid := substr(l_evid || ' ' || l_a.get(i).to_string, 1, 32000);
        end loop;
        l_ctype   := regexp_substr(l_notes || ' ' || l_evid, 'Customer Type:? ([A-Z]+)', 1, 1, null, 1);
        l_epct    := to_number(regexp_substr(l_notes, 'Percent split printed: ([0-9.]+)% energy', 1, 1, null, 1),
                               '999D9999', 'NLS_NUMERIC_CHARACTERS=''.,''');
        l_tpct    := to_number(regexp_substr(l_notes, 'energy charges, ([0-9.]+)% taxes', 1, 1, null, 1),
                               '999D9999', 'NLS_NUMERIC_CHARACTERS=''.,''');
        l_nmb_txt := regexp_substr(l_evid, 'Net Metering Benefit (Rs\. )?(-?[0-9][0-9,]*(\.[0-9]+)?)', 1, 1, null, 2);
        l_nmb     := bd_parse.to_amount(l_nmb_txt);

        l_l1_clob := l_l1.to_clob;
        delete from bd_bill where bill_code = c_prefix || p_bill_code;

        insert into bd_bill (bill_code, provider_hint, provider, file_name, mime_type, status, layout_family, l1_json)
        values (c_prefix || p_bill_code,
                case when upper(p_bill_code) like 'KESC%' then 'KE'
                     when upper(p_bill_code) like 'LESCO%' then 'LESCO'
                     when upper(p_bill_code) like 'IESCO%' then 'IESCO' end,
                l_provider,
                p_bill_code || '.json',
                null,
                'VALIDATED',
                l_family,
                l_l1_clob)
        returning bill_id into l_bill_id;

        -- scalar fields
        l_keys := l_l1.get_keys;
        for i in 1 .. l_keys.count loop
            l_key := l_keys(i);
            continue when l_key in ('charges', 'taxes');
            l_el := l_l1.get(l_key);
            v_t1 := case when l_el.is_null then null when l_el.is_string then l_l1.get_string(l_key) else l_el.to_string end;
            v_n1 := case when l_el.is_number then l_l1.get_number(l_key) end;
            v_d1 := case when l_el.is_string and l_key like '%date' then d(v_t1)
                         when l_el.is_string and l_key = 'bill_month' then per(v_t1) end;
            v_t2 := coalesce(s(l_conf, l_key), 'high');
            insert into bd_field (bill_id, field_name, value_text, value_num, value_date, evidence, confidence, source_pass)
            values (l_bill_id, l_key, v_t1, v_n1, v_d1, 'training fixture (hand-checked)', v_t2, 0);
        end loop;

        -- charge lines
        l_a := arr(l_l1, 'charges');
        l_seq := 0;
        for i in 0 .. l_a.get_size - 1 loop
            l_o    := treat(l_a.get(i) as json_object_t);
            l_type := s(l_o, 'type');
            l_seq  := l_seq + 1;
            v_t1 := coalesce(s(l_o, 'label'), charge_label(l_provider, l_type, l_fpa_per));
            v_n1 := n(l_o, 'amount');
            v_t2 := amount_text(v_n1);
            v_n2 := case when l_type = 'fpa' then n(l_fpa, 'units') end;
            v_n3 := case when l_type = 'fpa' then n(l_fpa, 'rate') end;
            v_d1 := case when l_type = 'fpa' then l_fpa_per end;
            insert into bd_charge_line (bill_id, seq, printed_label, section, line_type, amount_text, amount,
                                        units, rate, ref_period, evidence, include_in_l1)
            values (l_bill_id, l_seq, v_t1,
                    case when l_provider = 'KE' then 'Bill Calculation' else 'BILL CHARGES BREAKDOWN' end,
                    l_type, v_t2, v_n1, v_n2, v_n3, v_d1, 'training fixture', 'Y');
        end loop;
        if l_nmb is not null then
            l_seq := l_seq + 1;
            insert into bd_charge_line (bill_id, seq, printed_label, section, line_type, amount_text, amount, evidence, include_in_l1)
            values (l_bill_id, l_seq, 'Net Metering Benefit', 'Bill Calculation (below Current Bill Amount)',
                    'other', l_nmb_txt, l_nmb, 'training fixture net_metering_evidence', 'N');
        end if;

        -- tax lines
        l_a := arr(l_l1, 'taxes');
        for i in 0 .. l_a.get_size - 1 loop
            l_o    := treat(l_a.get(i) as json_object_t);
            l_type := s(l_o, 'type');
            v_t1 := coalesce(s(l_o, 'label'), tax_label(l_provider, l_type));
            v_n1 := n(l_o, 'amount');
            v_t2 := amount_text(v_n1);
            insert into bd_tax_line (bill_id, seq, printed_label, section, line_type, amount_text, amount, evidence, include_in_l1)
            values (l_bill_id, i + 1, v_t1,
                    case when l_provider = 'KE' then 'Taxes and Duties' else 'GOVT. CHARGES' end,
                    l_type, v_t2, v_n1, 'training fixture', 'Y');
        end loop;

        -- meter registers
        l_a := arr(l_fx, 'meter_registers');
        for i in 0 .. l_a.get_size - 1 loop
            l_o := treat(l_a.get(i) as json_object_t);
            v_t1 := s(l_o, 'name');
            v_n1 := n(l_o, 'previous');
            v_n2 := n(l_o, 'current');
            v_n3 := n(l_o, 'units');
            v_n4 := n(l_o, 'mdi');
            insert into bd_meter_register (bill_id, seq, register_name, previous_reading, current_reading, mf, units, mdi, evidence)
            values (l_bill_id, i + 1, v_t1, v_n1, v_n2,
                    to_number(regexp_substr(v_t1, 'MF ([0-9]+)', 1, 1, null, 1)),
                    v_n3, v_n4, 'training fixture');
        end loop;

        -- usage history
        l_a := arr(l_fx, 'history');
        for i in 0 .. l_a.get_size - 1 loop
            l_o := treat(l_a.get(i) as json_object_t);
            v_d1 := per(s(l_o, 'period'));
            v_t1 := s(l_o, 'label_printed');
            v_n1 := n(l_o, 'units');
            v_n2 := n(l_o, 'bill_amount');
            v_n3 := n(l_o, 'payment_amount');
            v_t2 := s(l_o, 'status');
            insert into bd_history (bill_id, source, seq, period, label_printed, units, bill_amount, payment_amount, status, evidence)
            values (l_bill_id, l_hsrc, i + 1, v_d1, v_t1, v_n1, v_n2, v_n3, v_t2, 'training fixture');
        end loop;

        -- KE billing and payment history panel
        l_a := arr(l_fx, 'payments');
        for i in 0 .. l_a.get_size - 1 loop
            l_o := treat(l_a.get(i) as json_object_t);
            v_d1 := per(s(l_o, 'period'));
            v_t1 := s(l_o, 'label_printed');
            v_n1 := n(l_o, 'billed_amount');
            v_n2 := n(l_o, 'payment_amount');
            v_t2 := s(l_o, 'pay_date');
            v_d2 := d(v_t2);
            insert into bd_history (bill_id, source, seq, period, label_printed, bill_amount, payment_amount,
                                    pay_date, pay_date_text, evidence)
            values (l_bill_id, 'payment-panel', i + 1, v_d1, v_t1, v_n1, v_n2, v_d2, v_t2, 'training fixture');
        end loop;

        -- late payment tiers ("<tier label> / <payable window text>")
        l_a := arr(l_fx, 'late_payment_tiers');
        for i in 0 .. l_a.get_size - 1 loop
            l_o     := treat(l_a.get(i) as json_object_t);
            l_label := s(l_o, 'label');
            l_slash := instr(l_label, ' / ');
            if upper(l_label) like '%NOT TO BE PAID%' then
                l_ntbp := true;
            end if;
            v_n1 := n(l_o, 'surcharge_amount');
            v_n2 := n(l_o, 'payable_amount');
            insert into bd_late_tier (bill_id, seq, tier_label, surcharge_pct, surcharge_amount, payable_amount, date_text, evidence)
            values (l_bill_id, i + 1,
                    case when l_slash > 0 then substr(l_label, 1, l_slash - 1) else l_label end,
                    to_number(regexp_substr(l_label, '\(([0-9.]+)%\)', 1, 1, null, 1)),
                    v_n1, v_n2,
                    case when l_slash > 0 then substr(l_label, l_slash + 3) end,
                    'training fixture');
        end loop;

        -- FPA reference
        if l_fpa is not null and (l_fpa_per is not null or n(l_fpa, 'amount') is not null) then
            v_n1 := n(l_fpa, 'units');
            v_n2 := n(l_fpa, 'rate');
            v_n3 := n(l_fpa, 'amount');
            v_t1 := s(l_fpa, 'source_text');
            insert into bd_fpa_ref (bill_id, seq, ref_period, units, rate, amount, source_text, source_text_translated, evidence)
            values (l_bill_id, 1, l_fpa_per, v_n1, v_n2, v_n3, v_t1, v_t1, 'training fixture');
        end if;

        -- record_bill-shaped extras for the answer builders
        l_ext.put('source', 'FIXTURE');
        l_ext.put('layout_family', l_family);
        l_ext.put('customer_type', l_ctype);
        l_ext.put('net_metering_indicators', arr(l_fx, 'net_metering_evidence'));
        l_tmp := json_object_t();
        l_tmp.put('energy_pct', l_epct);
        l_tmp.put('tax_pct', l_tpct);
        l_tmp.put('evidence', case when l_epct is not null then 'fixture notes: percent split printed' end);
        l_ext.put('percent_split', l_tmp);
        l_tmp := json_object_t();
        l_tmp.put('not_to_be_paid', l_ntbp);
        l_tmp.put('tiers', arr(l_fx, 'late_payment_tiers'));
        l_ext.put('late_payment', l_tmp);
        l_ext.put('history_source', case l_hsrc when 'bar-chart' then 'bar_chart' else 'table' end);
        l_tmp_a := json_array_t();
        if l_nmb is not null then
            l_tmp := json_object_t();
            l_tmp.put('printed_label', 'Net Metering Benefit');
            l_tmp.put('kind', 'net_metering_benefit');
            l_tmp.put('amount_text', l_nmb_txt);
            l_tmp.put('amount', l_nmb);
            l_tmp_a.append(l_tmp);
        end if;
        l_ext.put('summary_lines', l_tmp_a);
        if l_fpa is not null then
            l_ext.put('fpa_reference', l_fpa);
        end if;

        l_ext_clob := l_ext.to_clob;
        update bd_bill set extract_json = l_ext_clob where bill_id = l_bill_id;
        return l_bill_id;
    end load;

end bd_fixture;
/
