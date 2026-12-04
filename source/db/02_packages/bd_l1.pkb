create or replace package body bd_l1
as
    function to_json(p_bill_id in number) return clob
    is
        l_provider  varchar2(10);
        l_family    varchar2(1);
        l_ntbp      varchar2(10);
        l_tariff    varchar2(4000);
        l_load      number;
        l_bm        varchar2(7);
        l_rd        varchar2(10);
        l_isd       varchar2(10);
        l_due       varchar2(10);
        l_prev      number;
        l_cur       number;
        l_units     number;
        l_tch       number;
        l_ttx       number;
        l_cb        number;
        l_arr       number;
        l_pw        number;
        l_pa        number;
        l_tier_max  number;
        l_regs      pls_integer;
        l_charges   clob;
        l_taxes     clob;
        l_out       clob;
    begin
        begin
            select coalesce(provider, provider_hint), layout_family,
                   json_value(extract_json, '$.late_payment.not_to_be_paid')
              into l_provider, l_family, l_ntbp
              from bd_bill
             where bill_id = p_bill_id;
        exception
            when no_data_found then
                bd_core.raise_bd('BD-00402', 'Bill ' || p_bill_id || ' not found');
        end;

        select max(case when field_name = 'tariff'                  then value_text end),
               max(case when field_name = 'sanctioned_load_kw'      then value_num  end),
               max(case when field_name = 'bill_month'              then to_char(value_date, 'YYYY-MM') end),
               max(case when field_name = 'reading_date'            then to_char(value_date, 'YYYY-MM-DD') end),
               max(case when field_name = 'issue_date'              then to_char(value_date, 'YYYY-MM-DD') end),
               max(case when field_name = 'due_date'                then to_char(value_date, 'YYYY-MM-DD') end),
               max(case when field_name = 'previous_reading'        then value_num  end),
               max(case when field_name = 'current_reading'         then value_num  end),
               max(case when field_name = 'units_consumed'          then value_num  end),
               max(case when field_name = 'total_charges'           then value_num  end),
               max(case when field_name = 'total_taxes'             then value_num  end),
               max(case when field_name = 'current_bill'            then value_num  end),
               max(case when field_name = 'arrears'                 then value_num  end),
               max(case when field_name = 'payable_within_due_date' then value_num  end),
               max(case when field_name = 'payable_after_due_date'  then value_num  end)
          into l_tariff, l_load, l_bm, l_rd, l_isd, l_due, l_prev, l_cur, l_units,
               l_tch, l_ttx, l_cb, l_arr, l_pw, l_pa
          from bd_field
         where bill_id = p_bill_id;

        -- rule 2: several registers -> no single reading pair
        select count(*) into l_regs from bd_meter_register where bill_id = p_bill_id;
        if l_regs > 1 then
            l_prev := null;
            l_cur  := null;
        end if;

        -- rule 5: highest printed late payable; null when only text is printed
        select max(payable_amount) into l_tier_max from bd_late_tier where bill_id = p_bill_id;
        if l_pa is null and l_ntbp = 'true' then
            l_pa := null;
        elsif l_pa is null then
            l_pa := l_tier_max;
        elsif l_tier_max > l_pa then
            l_pa := l_tier_max;
        end if;

        select json_arrayagg(json_object('type' value line_type, 'amount' value amount) order by seq returning clob)
          into l_charges
          from bd_charge_line
         where bill_id = p_bill_id and include_in_l1 = 'Y' and amount is not null and amount <> 0;

        select json_arrayagg(json_object('type' value line_type, 'amount' value amount) order by seq returning clob)
          into l_taxes
          from bd_tax_line
         where bill_id = p_bill_id and include_in_l1 = 'Y' and amount is not null and amount <> 0;

        -- rule 3: IESCO / LESCO new format
        if l_family in ('B', 'C', 'E') then
            l_tch   := null;
            l_taxes := null;
        end if;
        l_charges := coalesce(l_charges, to_clob('[]'));
        l_taxes   := coalesce(l_taxes, to_clob('[]'));

        select json_object(
                   'provider'                value l_provider,
                   'tariff'                  value l_tariff,
                   'sanctioned_load_kw'      value l_load,
                   'bill_month'              value l_bm,
                   'reading_date'            value l_rd,
                   'issue_date'              value l_isd,
                   'due_date'                value l_due,
                   'previous_reading'        value l_prev,
                   'current_reading'         value l_cur,
                   'units_consumed'          value l_units,
                   'charges'                 value l_charges format json,
                   'total_charges'           value l_tch,
                   'taxes'                   value l_taxes format json,
                   'total_taxes'             value l_ttx,
                   'current_bill'            value l_cb,
                   'arrears'                 value l_arr,
                   'payable_within_due_date' value l_pw,
                   'payable_after_due_date'  value l_pa
                   null on null returning clob)
          into l_out
          from dual;
        return l_out;
    end to_json;

    function to_json_pretty(p_bill_id in number) return clob
    is
        l_json clob := to_json(p_bill_id);
        l_out  clob;
    begin
        select json_serialize(l_json returning clob pretty) into l_out from dual;
        return l_out;
    end to_json_pretty;

    procedure store(p_bill_id in number)
    is
        l_json clob := to_json(p_bill_id);
    begin
        update bd_bill set l1_json = l_json where bill_id = p_bill_id;
    end store;

end bd_l1;
/
