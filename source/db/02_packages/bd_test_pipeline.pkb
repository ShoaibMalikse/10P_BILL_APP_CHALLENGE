create or replace package body bd_test_pipeline
as
    c_crlf constant varchar2(2) := chr(13) || chr(10);
    c_null_prefix constant varchar2(40) := '{"provider":null,"tariff":null,';
    c_cnr  constant varchar2(40) := 'We could not read this bill';

    -- 1x1 PNG (synthetic, not a bill)
    c_png_hex constant varchar2(200) :=
        '89504E470D0A1A0A0000000D4948445200000001000000010806000000'
        || '1F15C4890000000D4944415478DA63F8CFC0F01F0005000201FFA3E1C9A50000000049454E44AE426082';

    function png return blob is
    begin
        return to_blob(hextoraw(c_png_hex));
    end png;

    function code_of(p_err in varchar2) return varchar2 is
    begin
        return bd_core.code_from_error(p_err);
    end code_of;

    function count_str(p_clob in clob, p_str in varchar2) return pls_integer is
        l_n   pls_integer := 0;
        l_pos number := 1;
    begin
        loop
            l_pos := dbms_lob.instr(p_clob, p_str, l_pos);
            exit when l_pos = 0 or l_pos is null;
            l_n := l_n + 1;
            l_pos := l_pos + length(p_str);
        end loop;
        return l_n;
    end count_str;

    procedure print_failed_checks(p_json in clob) is
    begin
        for r in (select name, status, detail
                    from json_table(p_json, '$.checks[*]'
                         columns (name varchar2(100) path '$.name',
                                  status varchar2(10) path '$.status',
                                  detail varchar2(1000) path '$.detail'))
                   where status <> 'pass') loop
            dbms_output.put_line('    check ' || r.name || ': ' || r.status || ' - ' || r.detail);
        end loop;
    end print_failed_checks;

    ----------------------------------------------------------------------------
    procedure test_csv is
        l_rows bd_csv.t_rows;
        l_csv  clob;
        l_err  varchar2(4000);
    begin
        bd_test.suite('BD_CSV reader / writer');
        l_rows := bd_csv.parse('a,b,c' || c_crlf || '1,"x, y","say ""hi"""' || c_crlf);
        bd_test.assert_eq('csv records', l_rows.count, 2);
        bd_test.assert_eq('csv quoted comma', l_rows(2)(2), 'x, y');
        bd_test.assert_eq('csv doubled quote', l_rows(2)(3), 'say "hi"');
        l_rows := bd_csv.parse('h1,h2' || chr(10) || 'A,' || chr(10) || ',"multi' || chr(10) || 'line"');
        bd_test.assert_eq('csv LF records', l_rows.count, 3);
        bd_test.assert_eq('csv empty last field count', l_rows(2).count, 2);
        bd_test.assert_null('csv empty last field', l_rows(2)(2));
        bd_test.assert_eq('csv embedded newline', l_rows(3)(2), 'multi' || chr(10) || 'line');
        l_rows := bd_csv.parse(unistr('\FEFF') || 'x,y' || c_crlf || c_crlf);
        bd_test.assert_eq('csv BOM skipped + blank line skipped', l_rows.count, 1);
        bd_test.assert_eq('csv BOM skipped value', l_rows(1)(1), 'x');
        bd_test.assert_eq('csv "" is an empty field', bd_csv.parse('"",z')(1).count, 2);
        begin
            l_rows := bd_csv.parse('a,"open');
            l_err := 'no error';
        exception when others then l_err := sqlerrm; end;
        bd_test.assert_eq('csv unterminated quote -> BD-00610', code_of(l_err), 'BD-00610');
        begin
            l_rows := bd_csv.parse('"a"b,c');
            l_err := 'no error';
        exception when others then l_err := sqlerrm; end;
        bd_test.assert_eq('csv text after quote -> BD-00610', code_of(l_err), 'BD-00610');

        bd_test.assert_eq('quote plain', bd_csv.quote('plain'), 'plain');
        bd_test.assert_eq('quote comma', bd_csv.quote('a,b'), '"a,b"');
        bd_test.assert_eq('quote json', bd_csv.quote('{"a":1}'), '"{""a"":1}"');
        bd_test.assert_eq('quote newline', bd_csv.quote('a' || chr(10) || 'b'), '"a' || chr(10) || 'b"');
        bd_test.assert_eq('detect_eol CRLF', bd_csv.eol_name(bd_csv.detect_eol('a' || c_crlf || 'b')), 'CRLF');
        bd_test.assert_eq('detect_eol LF', bd_csv.eol_name(bd_csv.detect_eol('"x' || c_crlf || '"' || chr(10))), 'LF');

        l_csv := 'id,json,txt' || c_crlf || 'K1,"{""provider"":""KE"",""charges"":[]}","He said ""no"", then left"' || c_crlf;
        bd_test.assert_true('round trip parse -> to_csv is byte-exact',
                            dbms_lob.compare(bd_csv.to_csv(bd_csv.parse(l_csv), c_crlf), l_csv) = 0);
        bd_test.assert_eq('field_at', bd_csv.field_at(l_csv, 2, 2), '{"provider":"KE","charges":[]}');
    end test_csv;

    ----------------------------------------------------------------------------
    -- (a) DEFAULT templates + FX_ training fixtures under temporary codes.
    --     Everything here is rolled back: the remap, the run, the CSVs.
    ----------------------------------------------------------------------------
    procedure test_default_roundtrip is
        type t_map is table of varchar2(100) index by varchar2(100);
        l_map   t_map;          -- template code -> FX bill code
        l_run   number;
        l_l1    clob;
        l_l2    clob;
        l_val   clob;
        l_rows  bd_csv.t_rows;
        l_tpl   bd_csv.t_rows;
        l_bill  number;
        l_exp   clob;
        l_ok1   pls_integer := 0;
        l_ok2   pls_integer := 0;
        l_null1 pls_integer := 0;
        l_cnr   pls_integer := 0;
        l_qbad  pls_integer := 0;
        l_code  varchar2(100);
        l_ord   pls_integer := 0;
        l_stored clob;
    begin
        bd_test.suite('(a) DEFAULT templates, FX_ training bills remapped (rolled back)');
        rollback;
        -- pair the 5 fixtures with the first template code of the same provider prefix
        for f in (select bill_code, regexp_replace(bill_code, '^FX_|_\d+$', '') prefix
                    from bd_bill where bill_code like 'FX\_%' escape '\' order by bill_code) loop
            select min(t.bill_code) into l_code
              from bd_l1_template t
             where t.template_set = 'DEFAULT'
               and t.bill_code like f.prefix || '\_%' escape '\'
               and not exists (select 1 from bd_bill b where b.bill_code = t.bill_code);
            -- a code already used by an earlier fixture of this loop is skipped
            while l_code is not null and l_map.exists(l_code) loop
                select min(t.bill_code) into l_code
                  from bd_l1_template t
                 where t.template_set = 'DEFAULT'
                   and t.bill_code like f.prefix || '\_%' escape '\'
                   and t.bill_code > l_code;
            end loop;
            if l_code is not null then
                l_map(l_code) := f.bill_code;
            end if;
        end loop;
        bd_test.assert_eq('5 fixtures mapped to template codes', l_map.count, 5);

        insert into bd_run (run_type, status, params_json) values ('BATCH', 'DONE', '{}')
        returning run_id into l_run;                                  -- not committed
        l_code := l_map.first;
        while l_code is not null loop
            update bd_bill set bill_code = l_code, run_id = l_run where bill_code = l_map(l_code);
            l_code := l_map.next(l_code);
        end loop;

        l_l1 := bd_batch.level1_csv(l_run);
        l_l2 := bd_batch.level2_csv(l_run);
        l_rows := bd_csv.parse(l_l1);
        bd_test.assert_eq('level1 records (header + 10)', l_rows.count, 11);
        bd_test.assert_eq('level1 header', l_rows(1)(1) || ',' || l_rows(1)(2), 'bill_id,json');
        bd_test.assert_eq('level1 CRLF line endings', count_str(l_l1, c_crlf), 11);
        bd_test.assert_eq('level1 no bare LF', count_str(l_l1, chr(10)), 11);
        for r in (select row_order, bill_code from bd_l1_template where template_set = 'DEFAULT' order by row_order) loop
            if l_rows(r.row_order + 1)(1) = r.bill_code then
                l_ord := l_ord + 1;
            end if;
            if l_map.exists(r.bill_code) then
                select l1_json into l_exp from bd_bill where bill_code = r.bill_code and run_id = l_run;
                if l_rows(r.row_order + 1)(2) = dbms_lob.substr(l_exp, 32767, 1) then
                    l_ok1 := l_ok1 + 1;
                end if;
            elsif l_rows(r.row_order + 1)(2) like c_null_prefix || '%' then
                l_null1 := l_null1 + 1;
            end if;
        end loop;
        bd_test.assert_eq('level1 bill_id order = template', l_ord, 10);
        bd_test.assert_eq('level1 json = stored l1_json for the 5 read bills', l_ok1, 5);
        bd_test.assert_eq('level1 all-null json for the 5 unread bills', l_null1, 5);

        l_rows := bd_csv.parse(l_l2);
        bd_test.assert_eq('level2 records (header + 120)', l_rows.count, 121);
        bd_test.assert_true('level2 CRLF record ends', count_str(l_l2, c_crlf) >= 121);
        for r in (select row_order, bill_code, question_id, question
                    from bd_question_template where template_set = 'DEFAULT' order by row_order) loop
            if l_rows(r.row_order + 1)(1) <> r.bill_code or l_rows(r.row_order + 1)(2) <> r.question_id
               or l_rows(r.row_order + 1)(3) <> r.question then
                l_qbad := l_qbad + 1;
            end if;
            if l_map.exists(r.bill_code) then
                select bill_id into l_bill from bd_bill where bill_code = r.bill_code and run_id = l_run;
                select max(dbms_lob.substr(answer, 4000, 1)) into l_exp from bd_answer
                 where bill_id = l_bill and question_id = r.question_id;
                if l_rows(r.row_order + 1)(4) = l_exp then
                    l_ok2 := l_ok2 + 1;
                end if;
            elsif l_rows(r.row_order + 1)(4) like c_cnr || '%' then
                l_cnr := l_cnr + 1;
            end if;
        end loop;
        bd_test.assert_eq('level2 bill_id/question_id/question byte-exact', l_qbad, 0);
        bd_test.assert_eq('level2 answers = BD_ANSWER (60, RFC round trip)', l_ok2, 60);
        bd_test.assert_eq('level2 could-not-read answers for unread bills', l_cnr, 60);

        l_val := bd_batch.validate_csv(l_run);
        bd_test.assert_eq('validate_csv ok', json_value(l_val, '$.ok'), 'true');
        print_failed_checks(l_val);
        select count(*), count(case when s = 'pass' then 1 end) into l_ord, l_ok1
          from json_table(l_val, '$.checks[*]' columns (s varchar2(10) path '$.status'));
        dbms_output.put_line('    validate_csv: ' || l_ord || ' checks, ' || l_ok1 || ' pass');

        -- the CSVs of an uncommitted run cannot be stored by the autonomous writer
        select level1_csv into l_stored from bd_run where run_id = l_run;
        bd_test.assert_true('nothing stored for the uncommitted test run', l_stored is null);
        rollback;
        select count(*) into l_ord from bd_bill where bill_code like 'FX\_%' escape '\';
        bd_test.assert_eq('fixtures restored after rollback', l_ord, 5);
    exception
        when others then
            dbms_output.put_line('FAIL (a) raised: ' || sqlerrm || ' ' || dbms_utility.format_error_backtrace);
            rollback;
            bd_test.assert_true('(a) completed without error', false);
    end test_default_roundtrip;

    ----------------------------------------------------------------------------
    -- (b) a run with none of the template's bills processed
    ----------------------------------------------------------------------------
    procedure test_unprocessed_run is
        l_run  number;
        l_l1   clob;
        l_l2   clob;
        l_val  clob;
        l_rows bd_csv.t_rows;
        l_n    pls_integer := 0;
        l_obj  json_object_t;
        l_keys json_key_list;
    begin
        bd_test.suite('(b) run with no processed bill (DEFAULT templates)');
        l_run := bd_batch.create_run('BATCH');
        l_l1  := bd_batch.level1_csv(l_run);
        l_l2  := bd_batch.level2_csv(l_run);

        l_rows := bd_csv.parse(l_l1);
        bd_test.assert_eq('level1 data rows', l_rows.count - 1, 10);
        for i in 2 .. l_rows.count loop
            l_obj := json_object_t.parse(l_rows(i)(2));
            l_keys := l_obj.get_keys;
            if l_keys.count = 18 and l_obj.get('provider').is_null and l_obj.get('payable_after_due_date').is_null then
                l_n := l_n + 1;
            end if;
        end loop;
        bd_test.assert_eq('level1 all-null 18-key JSON rows', l_n, 10);

        l_rows := bd_csv.parse(l_l2);
        bd_test.assert_eq('level2 data rows', l_rows.count - 1, 120);
        l_n := 0;
        for i in 2 .. l_rows.count loop
            if l_rows(i)(4) like c_cnr || '%' then
                l_n := l_n + 1;
            end if;
        end loop;
        bd_test.assert_eq('level2 could-not-read answers', l_n, 120);
        dbms_output.put_line('    sample answer: ' || l_rows(2)(4));

        l_val := bd_batch.validate_csv(l_run);
        bd_test.assert_eq('validate_csv ok (structure)', json_value(l_val, '$.ok'), 'true');
        print_failed_checks(l_val);

        select count(*) into l_n from bd_run
         where run_id = l_run and level1_csv is not null and level2_csv is not null;
        bd_test.assert_eq('CSVs stored on BD_RUN', l_n, 1);
        bd_test.assert_eq('run_status_json total', json_value(bd_batch.run_status_json(l_run), '$.total'), '0');
        bd_test.assert_eq('run_status_json bills []',
                          json_query(bd_batch.run_status_json(l_run), '$.bills'), '[]');

        -- templates uploaded with the run (LF line endings, training bill codes)
        bd_batch.load_templates(l_run,
            'bill_id,json' || chr(10) || 'KESC_0008,' || chr(10) || 'LESCO_0006,' || chr(10),
            'bill_id,question_id,question,answer' || chr(10)
            || 'KESC_0008,Q3,"How much fuel adjustment am I being charged (shown as FPA or FCA on the bill), and for which month?",' || chr(10)
            || 'LESCO_0006,Q1,Is this a net-metered (solar) connection or a standard connection? How did you tell?,' || chr(10));
        l_l1 := bd_batch.level1_csv(l_run);
        l_l2 := bd_batch.level2_csv(l_run);
        bd_test.assert_eq('RUN_ template: level1 rows', bd_csv.row_count(l_l1), 3);
        bd_test.assert_eq('RUN_ template: LF mirrored, no CR', dbms_lob.instr(l_l1, chr(13)), 0);
        bd_test.assert_eq('RUN_ template: level1 order', bd_csv.field_at(l_l1, 3, 1), 'LESCO_0006');
        bd_test.assert_eq('RUN_ template: level2 question kept', bd_csv.field_at(l_l2, 2, 3),
            'How much fuel adjustment am I being charged (shown as FPA or FCA on the bill), and for which month?');
        bd_test.assert_eq('RUN_ template: level2 LF', bd_csv.eol_name(bd_csv.detect_eol(l_l2)), 'LF');
        l_val := bd_batch.validate_csv(l_run);
        bd_test.assert_eq('RUN_ template: validate_csv ok', json_value(l_val, '$.ok'), 'true');
        print_failed_checks(l_val);
        begin
            bd_batch.load_templates(l_run, 'id,x' || chr(10) || 'A,', null);
            l_val := 'no error';
        exception when others then l_val := sqlerrm; end;
        bd_test.assert_eq('bad template header -> BD-00605', code_of(l_val), 'BD-00605');
        rollback;

        delete from bd_l1_template where template_set = 'RUN_' || l_run;
        delete from bd_question_template where template_set = 'RUN_' || l_run;
        delete from bd_run where run_id = l_run;
        commit;
    exception
        when others then
            dbms_output.put_line('FAIL (b) raised: ' || sqlerrm || ' ' || dbms_utility.format_error_backtrace);
            rollback;
            delete from bd_run where run_id = l_run;
            commit;
            bd_test.assert_true('(b) completed without error', false);
    end test_unprocessed_run;

    ----------------------------------------------------------------------------
    -- (c) error paths, ask offline, sync / async / cancel runs
    ----------------------------------------------------------------------------
    procedure test_errors is
        l_err    varchar2(4000);
        l_id     number;
        l_run    number;
        l_bill   number;
        l_bill2  number;
        l_status varchar2(30);
        l_code   varchar2(20);
        l_msg    varchar2(4000);
        l_json   clob;
        l_fx     number;
        l_n      pls_integer;
        l_t0     date;
        l_t_ans  timestamp with local time zone := systimestamp;
    begin
        bd_test.suite('(c) error paths');
        begin
            l_id := bd_pipeline.create_bill('ZZTEST_0001.gif', 'image/gif', png);
            l_err := 'no error';
        exception when others then l_err := sqlerrm; end;
        bd_test.assert_eq('create_bill image/gif -> BD-00651', code_of(l_err), 'BD-00651');
        begin
            l_id := bd_pipeline.create_bill('ZZTEST_0001.png', 'image/png', to_blob(utl_raw.cast_to_raw('this is not an image')));
            l_err := 'no error';
        exception when others then l_err := sqlerrm; end;
        bd_test.assert_eq('create_bill text as image/png -> BD-00651', code_of(l_err), 'BD-00651');
        begin
            l_id := bd_pipeline.create_bill('ZZTEST_0001.png', 'image/png', empty_blob());
            l_err := 'no error';
        exception when others then l_err := sqlerrm; end;
        bd_test.assert_eq('create_bill empty -> BD-00652', code_of(l_err), 'BD-00652');
        rollback;

        -- process without the Web Credential
        l_run  := bd_batch.create_run('BATCH');
        l_bill := bd_pipeline.create_bill('C:\upload\ZZTEST_0001.png', 'image/jpg', png, l_run);
        select bill_code, mime_type, img_width into l_msg, l_code, l_n from bd_bill where bill_id = l_bill;
        bd_test.assert_eq('bill_code from file name', l_msg, 'ZZTEST_0001');
        bd_test.assert_eq('mime from content', l_code, 'image/png');
        bd_test.assert_eq('PNG width read', l_n, 1);
        l_bill2 := bd_pipeline.create_bill('KESC_TEST.png', 'image/png', png, l_run);
        select provider_hint into l_code from bd_bill where bill_id = l_bill2;
        bd_test.assert_eq('provider_hint KESC -> KE', l_code, 'KE');
        l_id := bd_pipeline.create_bill('ZZTEST_0003.png', 'image/png', png, l_run);
        commit;

        bd_pipeline.process_bill(l_bill);
        select status, error_code, error_message into l_status, l_code, l_msg from bd_bill where bill_id = l_bill;
        bd_test.assert_eq('process_bill without key: status', l_status, 'ERROR');
        bd_test.assert_eq('process_bill without key: error_code', l_code, 'BD-00201');
        bd_test.assert_true('error_message is friendly (no ORA-)', l_msg not like '%ORA-%' and l_msg like '%API key%');
        dbms_output.put_line('    stored message: ' || l_msg);
        l_json := bd_pipeline.bill_status_json(l_bill);
        bd_test.assert_eq('bill_status_json step', json_value(l_json, '$.step'), 'Error');
        bd_test.assert_eq('bill_status_json error_code', json_value(l_json, '$.error_code'), 'BD-00201');
        begin
            bd_pipeline.process_bill(l_bill, p_raise => true);
            l_err := 'no error';
        exception when others then l_err := sqlerrm; end;
        bd_test.assert_eq('process_bill p_raise -> BD-00201', code_of(l_err), 'BD-00201');
        begin
            bd_pipeline.process_bill(-1);
            l_err := 'no error';
        exception when others then l_err := sqlerrm; end;
        bd_test.assert_eq('process_bill unknown bill -> BD-00654', code_of(l_err), 'BD-00654');
        begin
            l_json := bd_pipeline.ask(l_bill, 'What is my tariff?');
            l_err := 'no error';
        exception when others then l_err := sqlerrm; end;
        bd_test.assert_eq('ask on an unread bill -> BD-00656', code_of(l_err), 'BD-00656');

        -- preflight
        l_json := bd_pipeline.preflight_json;
        bd_test.assert_eq('preflight_json credential', json_value(l_json, '$.credential'), 'MISSING');
        bd_test.assert_eq('preflight_json ok', json_value(l_json, '$.ok'), 'false');
        bd_test.assert_eq('preflight_json extract prompt', json_value(l_json, '$.prompts.extract_system'), 'v1');
        dbms_output.put_line('    preflight_json: ' || dbms_lob.substr(l_json, 400, 1));

        -- ask on a training fixture without a key
        bd_test.suite('(c) ask without an API key (training fixture FX_KESC_0008)');
        l_fx := bd_fixture.bill_id_of('KESC_0008');
        l_json := bd_pipeline.ask(l_fx, bd_qa.question_text('Q5'));
        bd_test.assert_eq('exact canonical question -> intent', json_value(l_json, '$.intent'), 'Q5');
        bd_test.assert_eq('exact canonical question -> source', json_value(l_json, '$.source'), 'CANONICAL');
        bd_test.assert_eq('exact canonical question -> builder answer',
                          json_value(l_json, '$.answer' returning varchar2(4000)),
                          bd_qa.answer_canonical(l_fx, 'Q5').answer_text);
        l_json := bd_pipeline.ask(l_fx, 'How much of my bill is taxes?');
        bd_test.assert_eq('router down -> keyword TAX_SHARE', json_value(l_json, '$.intent'), 'TAX_SHARE');
        bd_test.assert_eq('TAX_SHARE answer = builder',
                          json_value(l_json, '$.answer' returning varchar2(4000)),
                          bd_qa.answer_extra(l_fx, 'TAX_SHARE').answer_text);
        l_json := bd_pipeline.ask(l_fx, 'How many months in my history went above 200 units?');
        bd_test.assert_eq('router down -> keyword MONTHS_ABOVE', json_value(l_json, '$.intent'), 'MONTHS_ABOVE');
        bd_test.assert_eq('MONTHS_ABOVE answer = builder(200)',
                          json_value(l_json, '$.answer' returning varchar2(4000)),
                          bd_qa.answer_extra(l_fx, 'MONTHS_ABOVE', 200).answer_text);
        begin
            l_json := bd_pipeline.ask(l_fx, 'What does the tariff code on my bill mean?');
            l_err := 'no error';
        exception when others then l_err := sqlerrm; end;
        -- BD-00201 (no key) once the router prompt is installed; BD-00655 while it is not
        select count(*) into l_n from bd_prompt where name = 'router' and is_active = 'Y';
        bd_test.assert_eq('free-form question without key -> no answer, clear BD error',
                          code_of(l_err), case when l_n > 0 then 'BD-00201' else 'BD-00655' end);
        dbms_output.put_line('    free-form without key: ' || regexp_replace(l_err, '^ORA-\d+: ', ''));
        select count(*) into l_n from bd_answer
         where bill_id = l_fx and question_id is null and created_on >= l_t_ans;
        bd_test.assert_eq('3 free-form BD_ANSWER rows persisted', l_n, 3);
        delete from bd_answer where bill_id = l_fx and question_id is null and created_on >= l_t_ans;
        commit;

        -- runs
        bd_test.suite('(c) runs: sync, async (DBMS_SCHEDULER), cancel');
        bd_batch.start_run(l_run, p_async => false);
        l_json := bd_batch.run_status_json(l_run);
        bd_test.assert_eq('sync run status', json_value(l_json, '$.status'), 'DONE');
        bd_test.assert_eq('sync run total', json_value(l_json, '$.total'), '3');
        bd_test.assert_eq('sync run errors', json_value(l_json, '$.errors'), '3');

        bd_batch.start_run(l_run, p_parallel => 2, p_async => true);
        l_t0 := sysdate;
        loop
            select status into l_status from bd_run where run_id = l_run;
            exit when l_status <> 'RUNNING' or sysdate > l_t0 + 180 / 86400;
            dbms_session.sleep(2);
        end loop;
        dbms_output.put_line('    async run finished in ' || round((sysdate - l_t0) * 86400) || ' s');
        l_json := bd_batch.run_status_json(l_run);
        bd_test.assert_eq('async run status', json_value(l_json, '$.status'), 'DONE');
        bd_test.assert_eq('async run errors', json_value(l_json, '$.errors'), '3');
        select count(*) into l_n from bd_bill
         where run_id = l_run and status = 'ERROR' and error_code = 'BD-00201';
        bd_test.assert_eq('async: all 3 bills ERROR BD-00201 (job APEX session ok)', l_n, 3);
        select count(*) into l_n from user_scheduler_jobs where job_name like 'BD\_RUN\_' || l_run || '\_%' escape '\';
        bd_test.assert_eq('async: jobs dropped after the run', l_n, 0);
        select count(*) into l_n from user_scheduler_job_run_details
         where job_name like 'BD\_RUN\_' || l_run || '\_%' escape '\';
        bd_test.assert_eq('async: one job per bill ran (2 started, 1 chained)', l_n, 3);

        delete from bd_bill where run_id = l_run;
        commit;
        begin
            bd_batch.start_run(l_run, p_async => false);
            l_err := 'no error';
        exception when others then l_err := sqlerrm; end;
        bd_test.assert_eq('start_run without bills -> BD-00603', code_of(l_err), 'BD-00603');
        rollback;
        delete from bd_run where run_id = l_run;
        commit;
        l_run := bd_batch.create_run('BATCH');
        bd_batch.cancel_run(l_run);
        select status into l_status from bd_run where run_id = l_run;
        bd_test.assert_eq('cancel_run of a queued run', l_status, 'CANCELLED');
        delete from bd_run where run_id = l_run;
        commit;
    exception
        when others then
            dbms_output.put_line('FAIL (c) raised: ' || sqlerrm || ' ' || dbms_utility.format_error_backtrace);
            rollback;
            delete from bd_bill where run_id = l_run;
            delete from bd_run where run_id = l_run;
            commit;
            bd_test.assert_true('(c) completed without error', false);
    end test_errors;

    ----------------------------------------------------------------------------
    procedure run_all is
        -- test_errors simulates "no API key": point both providers' credential keys at a
        -- static id that does not exist (committed, so scheduler jobs see it too), then restore.
        l_cred_a varchar2(255) := bd_core.get_config('WEB_CREDENTIAL', 'BD_ANTHROPIC');
        l_cred_g varchar2(255) := bd_core.get_config('GEMINI_WEB_CREDENTIAL', 'BD_GEMINI');
        procedure set_creds(p_a in varchar2, p_g in varchar2) is
        begin
            bd_core.set_config('WEB_CREDENTIAL', p_a);
            bd_core.set_config('GEMINI_WEB_CREDENTIAL', p_g);
            commit;
        end set_creds;
    begin
        bd_test.reset;
        test_csv;
        test_default_roundtrip;
        test_unprocessed_run;
        set_creds('BD_TEST_NO_KEY', 'BD_TEST_NO_KEY');
        begin
            test_errors;
        exception
            when others then
                set_creds(l_cred_a, l_cred_g);
                raise;
        end;
        set_creds(l_cred_a, l_cred_g);
        bd_test.summary;
    end run_all;

end bd_test_pipeline;
/
