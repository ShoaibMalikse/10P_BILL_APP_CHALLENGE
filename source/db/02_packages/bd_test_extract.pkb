create or replace package body bd_test_extract
as
    type t_result is record (
        bill_code   varchar2(100),
        family      varchar2(1),
        fields_ok   pls_integer,
        fields_tot  pls_integer,
        json_equal  varchar2(1),
        stable      varchar2(1),
        key_order   varchar2(1),
        fails       varchar2(4000),
        warns       varchar2(4000),
        n_xflags    pls_integer
    );
    type t_results  is table of t_result index by pls_integer;
    type t_expected is table of clob index by varchar2(100);

    g_results  t_results;
    g_expected t_expected;
    g_passed   pls_integer := 0;
    g_failed   pls_integer := 0;

    c_keys constant varchar2(1000) :=
        'provider,tariff,sanctioned_load_kw,bill_month,reading_date,issue_date,due_date,previous_reading,'
        || 'current_reading,units_consumed,charges,total_charges,taxes,total_taxes,current_bill,arrears,'
        || 'payable_within_due_date,payable_after_due_date';

    procedure ok(p_name in varchar2, p_cond in boolean, p_detail in varchar2 default null) is
    begin
        if coalesce(p_cond, false) then
            g_passed := g_passed + 1;
        else
            g_failed := g_failed + 1;
            dbms_output.put_line('  FAIL ' || p_name || case when p_detail is not null then ' | ' || p_detail end);
        end if;
    end ok;

    procedure reset is
    begin
        g_results.delete;
        g_expected.delete;
        g_passed := 0;
        g_failed := 0;
    end reset;

    ----------------------------------------------------------------------------
    function ensure_bill(p_bill_code in varchar2) return number
    is
        l_id   number;
        l_code varchar2(100) := 'TRAIN_' || upper(p_bill_code);
        l_hint varchar2(10);
    begin
        select max(bill_id) into l_id from bd_bill where bill_code = l_code;
        if l_id is null then
            l_hint := case when upper(p_bill_code) like 'KESC%' then 'KE'
                           when upper(p_bill_code) like 'IESCO%' then 'IESCO'
                           when upper(p_bill_code) like 'LESCO%' then 'LESCO' end;
            insert into bd_bill (bill_code, provider_hint, file_name, mime_type, status)
            values (l_code, l_hint,
                    upper(p_bill_code) || case when l_hint = 'IESCO' then '.jpg' else '.png' end,
                    case when l_hint = 'IESCO' then 'image/jpeg' else 'image/png' end, 'NEW')
            returning bill_id into l_id;
        end if;
        return l_id;
    end ensure_bill;

    ----------------------------------------------------------------------------
    -- field-level comparison of one key
    function key_equal(p_act in json_object_t, p_exp in json_object_t, p_key in varchar2,
                       o_why out varchar2) return boolean
    is
        l_a  json_element_t;
        l_e  json_element_t;
        l_aa json_array_t;
        l_ea json_array_t;
        l_ao json_object_t;
        l_eo json_object_t;
    begin
        if not p_act.has(p_key) then
            o_why := 'key missing';
            return false;
        end if;
        l_a := p_act.get(p_key);
        l_e := p_exp.get(p_key);
        if l_e is null or l_e.is_null then
            o_why := 'expected null, got ' || l_a.to_string;
            return l_a.is_null;
        end if;
        o_why := 'expected ' || l_e.to_string || ', got ' || l_a.to_string;
        if l_e.is_number then
            return l_a.is_number and p_act.get_number(p_key) = p_exp.get_number(p_key);
        elsif l_e.is_string then
            return l_a.is_string and p_act.get_string(p_key) = p_exp.get_string(p_key);
        elsif l_e.is_array then
            if not l_a.is_array then
                return false;
            end if;
            l_aa := p_act.get_array(p_key);
            l_ea := p_exp.get_array(p_key);
            if l_aa.get_size <> l_ea.get_size then
                return false;
            end if;
            for i in 0 .. l_ea.get_size - 1 loop
                l_ao := treat(l_aa.get(i) as json_object_t);
                l_eo := treat(l_ea.get(i) as json_object_t);
                if l_ao.get_string('type') <> l_eo.get_string('type')
                   or not l_ao.get('amount').is_number
                   or l_ao.get_number('amount') <> l_eo.get_number('amount') then
                    return false;
                end if;
            end loop;
            return true;
        end if;
        return false;
    end key_equal;

    ----------------------------------------------------------------------------
    procedure run_case(
        p_bill_code   in varchar2,
        p_family      in varchar2,
        p_tool_input  in clob,
        p_expected_l1 in clob
    ) is
        l_bill   number;
        l_l1a    clob;
        l_l1b    clob;
        l_act    json_object_t;
        l_exp    json_object_t;
        l_keys   json_key_list;
        l_order  varchar2(1000);
        l_why    varchar2(4000);
        l_eq     varchar2(1);
        l_flags  clob;
        l_r      t_result;
        l_key    varchar2(100);
        l_n      pls_integer := 0;
    begin
        dbms_output.put_line('== ' || p_bill_code);
        l_bill := ensure_bill(p_bill_code);
        g_expected(p_bill_code) := p_expected_l1;

        -- raw pass-1 extraction row, as BD_LLM would store it
        delete from bd_extraction where bill_id = l_bill and pass_no = 1;
        insert into bd_extraction (bill_id, pass_no, model, tool_input_json, stop_reason)
        values (l_bill, 1, 'synthetic-fixture', p_tool_input, 'tool_use');

        bd_extract.persist_tool_input(l_bill, 1, p_tool_input);
        l_flags := bd_validate.run(l_bill);
        bd_l1.store(l_bill);
        l_l1a := bd_l1.to_json(l_bill);
        l_l1b := bd_l1.to_json(l_bill);

        l_r.bill_code := p_bill_code;
        select layout_family into l_r.family from bd_bill where bill_id = l_bill;
        ok(p_bill_code || ' layout family', l_r.family = p_family, l_r.family);

        -- stability, single line, key order
        l_r.stable := case when dbms_lob.compare(l_l1a, l_l1b) = 0 and instr(l_l1a, chr(10)) = 0 then 'Y' else 'N' end;
        ok(p_bill_code || ' byte-stable single line', l_r.stable = 'Y');
        l_act  := json_object_t.parse(l_l1a);
        l_exp  := json_object_t.parse(p_expected_l1);
        l_keys := l_act.get_keys;
        for i in 1 .. l_keys.count loop
            l_order := l_order || case when i > 1 then ',' end || l_keys(i);
        end loop;
        l_r.key_order := case when l_order = c_keys then 'Y' else 'N' end;
        ok(p_bill_code || ' 18 keys in brief order', l_r.key_order = 'Y', l_order);

        -- field by field
        l_r.fields_ok := 0;
        l_r.fields_tot := 0;
        for i in 1 .. regexp_count(c_keys, '[^,]+') loop
            l_key := regexp_substr(c_keys, '[^,]+', 1, i);
            l_r.fields_tot := l_r.fields_tot + 1;
            if key_equal(l_act, l_exp, l_key, l_why) then
                l_r.fields_ok := l_r.fields_ok + 1;
                g_passed := g_passed + 1;
            else
                ok(p_bill_code || '.' || l_key, false, l_why);
            end if;
        end loop;

        select case when json_equal(l_l1a, p_expected_l1) then 'Y' else 'N' end into l_eq from dual;
        l_r.json_equal := l_eq;
        ok(p_bill_code || ' JSON_EQUAL(level1, fixture)', l_eq = 'Y');

        -- validation flags
        for c in (select id, status, message
                    from json_table(l_flags, '$.checks[*]'
                             columns (id varchar2(100) path '$.id',
                                      status varchar2(10) path '$.status',
                                      message varchar2(4000) path '$.message'))
                   where status in ('fail', 'warn', 'review')) loop
            dbms_output.put_line('  check ' || rpad(c.status, 6) || ' ' || c.id || ': ' || c.message);
            if c.status = 'fail' then
                l_r.fails := l_r.fails || case when l_r.fails is not null then ' ' end || c.id;
            else
                l_r.warns := l_r.warns || case when l_r.warns is not null then ' ' end || c.id;
            end if;
        end loop;
        for f in (select path, flag
                    from json_table(l_flags, '$.extract_flags[*]'
                             columns (path varchar2(200) path '$.path', flag varchar2(1000) path '$.flag'))) loop
            l_n := l_n + 1;
            dbms_output.put_line('  extract-flag ' || f.path || ': ' || f.flag);
        end loop;
        l_r.n_xflags := l_n;
        dbms_output.put_line('  L1 ' || l_l1a);
        g_results(g_results.count + 1) := l_r;
    end run_case;

    ----------------------------------------------------------------------------
    procedure test_merge_verify
    is
        l_bill  number;
        l_base  clob;
        l_p2    json_object_t;
        l_f     json_object_t;
        l_fld   json_object_t;
        l_rr    json_array_t;
        l_txt   clob;
        l_val   number;
        l_src   number;
        l_eq    varchar2(1);
        l_n     number;
    begin
        dbms_output.put_line('== merge_verify (TRAIN_KESC_0008)');
        if not g_expected.exists('KESC_0008') then
            ok('merge_verify needs run_case KESC_0008 first', false);
            return;
        end if;
        l_bill := ensure_bill('KESC_0008');
        select tool_input_json into l_base from bd_extraction where bill_id = l_bill and pass_no = 1;

        -- 1. pass 2 misreads total_charges (2,680.62): fails charges_sum -> pass 1 kept
        l_p2  := json_object_t.parse(l_base);
        l_f   := l_p2.get_object('fields');
        l_fld := l_f.get_object('total_charges');
        l_fld.put('value', 2680.62);
        l_fld.put('printed_text', '2,680.62');
        l_fld.put('confidence', 'medium');
        l_f.put('total_charges', l_fld);
        l_p2.put('fields', l_f);
        l_rr := json_array_t('["fields.total_charges"]');
        l_p2.put('reread_fields', l_rr);
        l_txt := l_p2.to_clob;
        bd_extract.merge_verify(l_bill, l_txt);
        select value_num, source_pass into l_val, l_src
          from bd_field where bill_id = l_bill and field_name = 'total_charges';
        ok('merge: wrong pass-2 total_charges rejected', l_val = 2860.62 and l_src = 1,
           'value ' || l_val || ' pass ' || l_src);

        -- 2. pass 2 confirms arrears -> accepted, source_pass 2
        l_p2  := json_object_t.parse(l_base);
        l_f   := l_p2.get_object('fields');
        l_fld := l_f.get_object('arrears');
        l_fld.put('evidence', 'Previous Dues tile (re-read): Rs. -0.53');
        l_f.put('arrears', l_fld);
        l_p2.put('fields', l_f);
        l_p2.put('reread_fields', json_array_t('["$.fields.arrears.value"]'));
        l_txt := l_p2.to_clob;
        bd_extract.merge_verify(l_bill, l_txt);
        select value_num, source_pass into l_val, l_src
          from bd_field where bill_id = l_bill and field_name = 'arrears';
        ok('merge: agreeing pass-2 arrears accepted', l_val = -0.53 and l_src = 2,
           'value ' || l_val || ' pass ' || l_src);

        -- 3. pass 2 re-reads a 1st-pass error: units 115 -> pass 1 had a wrong
        --    current_reading 8917 (fails readings_units); pass 2 reads 8970 (passes)
        l_p2  := json_object_t.parse(l_base);
        l_f   := l_p2.get_object('fields');
        l_fld := l_f.get_object('current_reading');
        l_fld.put('value', 8917);
        l_fld.put('printed_text', '8917');
        l_f.put('current_reading', l_fld);
        l_p2.put('fields', l_f);
        l_txt := l_p2.to_clob;
        bd_extract.persist_tool_input(l_bill, 1, l_txt);         -- bad pass 1
        ok('merge: bad pass 1 fails readings_units', bd_validate.fail_count(l_bill, 'fields.current_reading') = 1);
        l_p2.put('reread_fields', json_array_t('["fields.current_reading"]'));
        l_fld.put('value', 8970);
        l_fld.put('printed_text', '8970');
        l_f.put('current_reading', l_fld);
        l_p2.put('fields', l_f);
        l_txt := l_p2.to_clob;
        bd_extract.merge_verify(l_bill, l_txt);
        select value_num, source_pass into l_val, l_src
          from bd_field where bill_id = l_bill and field_name = 'current_reading';
        ok('merge: corrected pass-2 reading accepted', l_val = 8970 and l_src = 2,
           'value ' || l_val || ' pass ' || l_src);
        select count(*) into l_n
          from bd_bill b, json_table(b.flags_json, '$.extract_flags[*]' columns (flag varchar2(1000) path '$.flag')) j
         where b.bill_id = l_bill and j.flag like 'verify:%';
        ok('merge: verify notes recorded in flags_json', l_n >= 1, 'notes ' || l_n);

        -- restore the clean pass-1 state
        bd_extract.persist_tool_input(l_bill, 1, l_base);
        bd_validate.run(l_bill);
        bd_l1.store(l_bill);
        select case when json_equal(bd_l1.to_json(l_bill), g_expected('KESC_0008')) then 'Y' else 'N' end
          into l_eq from dual;
        ok('merge: restored KESC_0008 Level 1 equals fixture', l_eq = 'Y');
    end test_merge_verify;

    ----------------------------------------------------------------------------
    procedure summary
    is
        l_ok  pls_integer := 0;
        l_tot pls_integer := 0;
    begin
        dbms_output.put_line(null);
        dbms_output.put_line('BILL        FAM  FIELDS  JSON_EQ  STABLE  KEYS  FAIL CHECKS            WARN/REVIEW CHECKS                              XFLAGS');
        for i in 1 .. g_results.count loop
            dbms_output.put_line(rpad(g_results(i).bill_code, 12) || rpad(g_results(i).family, 5)
                || rpad(g_results(i).fields_ok || '/' || g_results(i).fields_tot, 8)
                || rpad(g_results(i).json_equal, 9) || rpad(g_results(i).stable, 8) || rpad(g_results(i).key_order, 6)
                || rpad(nvl(g_results(i).fails, '-'), 23) || rpad(nvl(g_results(i).warns, '-'), 48)
                || g_results(i).n_xflags);
            l_ok  := l_ok  + g_results(i).fields_ok;
            l_tot := l_tot + g_results(i).fields_tot;
        end loop;
        dbms_output.put_line('FIELD ACCURACY: ' || l_ok || '/' || l_tot || ' = '
            || case when l_tot > 0 then to_char(round(100 * l_ok / l_tot, 1), 'FM990.0') end || '%');
        dbms_output.put_line('BD_TEST_EXTRACT SUMMARY: ' || g_passed || ' passed, ' || g_failed || ' failed');
    end summary;

end bd_test_extract;
/
