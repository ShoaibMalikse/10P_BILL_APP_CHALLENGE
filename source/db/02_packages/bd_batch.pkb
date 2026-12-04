create or replace package body bd_batch
as
    ----------------------------------------------------------------------------
    -- Notes
    --   * Template metadata (header lines, line ending) has no column in the
    --     template tables, so it is kept as JSON
    --       {"l1_header":"bill_id,json","l2_header":"...","eol":"CRLF|LF"}
    --     in BD_CONFIG key CSV_TEMPLATE_DEFAULT (set DEFAULT) or in
    --     BD_RUN.params_json.templates (set RUN_<id>).
    --   * Template set used by a run, per level: RUN_<id> when loaded; else
    --     DEFAULT when the run has no bills or at least one of its bill codes is
    --     in DEFAULT; else no template (rows = the run's bill codes in order,
    --     the 12 canonical questions, default headers).
    --   * Async runs: one DBMS_SCHEDULER job per bill, BD_RUN_<run>_<bill_id>.
    --     start_run starts the first p_parallel; each job, when its bill is
    --     done, starts the next NEW bill (so at most p_parallel run at once and
    --     no coordinator job holds a job slave), updates the run counters, and
    --     the job that finds no open bill left sets the run DONE. Each job calls
    --     bd_llm.ensure_apex_session first. The job text is kept in
    --     BD_RUN.params_json.job_action.
    ----------------------------------------------------------------------------
    c_default_set constant varchar2(10) := 'DEFAULT';
    c_l1_header   constant varchar2(100) := 'bill_id,json';
    c_l2_header   constant varchar2(100) := 'bill_id,question_id,question,answer';
    c_cfg_default constant varchar2(30)  := 'CSV_TEMPLATE_DEFAULT';

    c_null_l1 constant varchar2(1000) :=
        '{"provider":null,"tariff":null,"sanctioned_load_kw":null,"bill_month":null,'
        || '"reading_date":null,"issue_date":null,"due_date":null,"previous_reading":null,'
        || '"current_reading":null,"units_consumed":null,"charges":null,"total_charges":null,'
        || '"taxes":null,"total_taxes":null,"current_bill":null,"arrears":null,'
        || '"payable_within_due_date":null,"payable_after_due_date":null}';

    type t_keys is table of varchar2(30);
    c_l1_keys constant t_keys := t_keys(
        'provider','tariff','sanctioned_load_kw','bill_month','reading_date','issue_date',
        'due_date','previous_reading','current_reading','units_consumed','charges',
        'total_charges','taxes','total_taxes','current_bill','arrears',
        'payable_within_due_date','payable_after_due_date');

    type t_meta is record (
        l1_header varchar2(4000),
        l2_header varchar2(4000),
        eol       varchar2(2)
    );

    type t_tpl_row is record (
        bill_code   varchar2(100),
        question_id varchar2(10),
        question    varchar2(4000)
    );
    type t_tpl_rows is table of t_tpl_row index by pls_integer;

    ----------------------------------------------------------------------------
    -- helpers
    ----------------------------------------------------------------------------
    procedure check_run(p_run_id in number)
    is
        l_cnt pls_integer;
    begin
        select count(*) into l_cnt from bd_run where run_id = p_run_id;
        if l_cnt = 0 then
            bd_core.raise_bd('BD-00601', 'Run ' || p_run_id || ' does not exist.');
        end if;
    end check_run;

    function job_prefix(p_run_id in number) return varchar2
    is
    begin
        return 'BD_RUN_' || p_run_id || '_';
    end job_prefix;

    function job_like(p_run_id in number) return varchar2
    is
    begin
        return replace(job_prefix(p_run_id), '_', '\_') || '%';
    end job_like;

    function set_name(p_run_id in number) return varchar2
    is
    begin
        return case when p_run_id is null then c_default_set else 'RUN_' || p_run_id end;
    end set_name;

    function get_meta(p_set in varchar2) return t_meta
    is
        l_meta t_meta;
        l_txt  varchar2(32767);
        l_obj  json_object_t;
        l_run  number;
    begin
        l_meta.l1_header := c_l1_header;
        l_meta.l2_header := c_l2_header;
        l_meta.eol       := bd_csv.c_crlf;
        if p_set = c_default_set then
            l_txt := bd_core.get_config(c_cfg_default);
        elsif p_set like 'RUN\_%' escape '\' then
            l_run := to_number(substr(p_set, 5) default null on conversion error);
            begin
                select json_query(params_json, '$.templates' returning varchar2(4000))
                  into l_txt
                  from bd_run where run_id = l_run;
            exception
                when no_data_found then null;
            end;
        end if;
        if l_txt is not null then
            l_obj := json_object_t.parse(l_txt);
            l_meta.l1_header := coalesce(l_obj.get_string('l1_header'), l_meta.l1_header);
            l_meta.l2_header := coalesce(l_obj.get_string('l2_header'), l_meta.l2_header);
            l_meta.eol       := bd_csv.eol_value(l_obj.get_string('eol'));
        end if;
        return l_meta;
    end get_meta;

    -- 'RUN_<id>' | 'DEFAULT' | null (no template) for level 1 or 2
    function resolve_set(p_run_id in number, p_level in pls_integer) return varchar2
    is
        l_cnt   pls_integer;
        l_bills pls_integer;
        l_match pls_integer;
        l_set   varchar2(100) := set_name(p_run_id);
    begin
        if p_level = 1 then
            select count(*) into l_cnt from bd_l1_template where template_set = l_set;
        else
            select count(*) into l_cnt from bd_question_template where template_set = l_set;
        end if;
        if l_cnt > 0 then
            return l_set;
        end if;

        if p_level = 1 then
            select count(*) into l_cnt from bd_l1_template where template_set = c_default_set;
            select count(*) into l_match from bd_bill b
             where b.run_id = p_run_id
               and exists (select 1 from bd_l1_template t
                            where t.template_set = c_default_set and t.bill_code = b.bill_code);
        else
            select count(*) into l_cnt from bd_question_template where template_set = c_default_set;
            select count(*) into l_match from bd_bill b
             where b.run_id = p_run_id
               and exists (select 1 from bd_question_template t
                            where t.template_set = c_default_set and t.bill_code = b.bill_code);
        end if;
        select count(*) into l_bills from bd_bill where run_id = p_run_id;
        if l_cnt > 0 and (l_bills = 0 or l_match > 0) then
            return c_default_set;
        end if;
        return null;
    end resolve_set;

    -- template rows of a level (or the fallback built from the run's bills)
    function template_rows(p_run_id in number, p_level in pls_integer, p_set in varchar2) return t_tpl_rows
    is
        l_rows t_tpl_rows;
        i      pls_integer := 0;
    begin
        if p_set is not null and p_level = 1 then
            for r in (select bill_code from bd_l1_template where template_set = p_set order by row_order) loop
                i := i + 1;
                l_rows(i).bill_code := r.bill_code;
            end loop;
        elsif p_set is not null then
            for r in (select bill_code, question_id, question from bd_question_template
                       where template_set = p_set order by row_order) loop
                i := i + 1;
                l_rows(i).bill_code   := r.bill_code;
                l_rows(i).question_id := r.question_id;
                l_rows(i).question    := r.question;
            end loop;
        else
            for r in (select distinct bill_code from bd_bill where run_id = p_run_id order by bill_code) loop
                if p_level = 1 then
                    i := i + 1;
                    l_rows(i).bill_code := r.bill_code;
                else
                    for q in 1 .. 12 loop
                        i := i + 1;
                        l_rows(i).bill_code   := r.bill_code;
                        l_rows(i).question_id := 'Q' || q;
                        l_rows(i).question    := bd_qa.question_text('Q' || q);
                    end loop;
                end if;
            end loop;
        end if;
        return l_rows;
    end template_rows;

    -- the bill of the run for a code: latest one with a Level 1 object, else latest
    function bill_for(p_run_id in number, p_code in varchar2) return number
    is
        l_id number;
    begin
        select max(bill_id) keep (dense_rank first
                   order by case when l1_json is not null then 0 else 1 end, bill_id desc)
          into l_id
          from bd_bill
         where run_id = p_run_id
           and bill_code = p_code;
        return l_id;
    end bill_for;

    procedure store_csv(p_run_id in number, p_level in pls_integer, p_csv in clob)
    is
        pragma autonomous_transaction;
    begin
        if p_level = 1 then
            update bd_run set level1_csv = p_csv where run_id = p_run_id;
        else
            update bd_run set level2_csv = p_csv where run_id = p_run_id;
        end if;
        commit;
    exception
        when others then
            rollback;
            raise;
    end store_csv;

    function one_line(p_json in clob) return clob
    is
    begin
        -- JSON strings cannot hold raw line breaks, so these are whitespace only
        if dbms_lob.instr(p_json, chr(10)) > 0 or dbms_lob.instr(p_json, chr(13)) > 0 then
            return replace(replace(p_json, chr(13), ''), chr(10), '');
        end if;
        return p_json;
    end one_line;

    function could_not_read(p_run_id in number, p_code in varchar2, p_bill_id in number) return varchar2
    is
        l_status bd_bill.status%type;
        l_code   bd_bill.error_code%type;
    begin
        if p_bill_id is null then
            return 'We could not read this bill: no image for ' || p_code
                || ' was processed in this run, so this question cannot be answered. Nothing has been guessed.';
        end if;
        select status, error_code into l_status, l_code from bd_bill where bill_id = p_bill_id;
        if l_status = 'ERROR' then
            return 'We could not read this bill (' || nvl(l_code, 'error')
                || '), so this question cannot be answered. Nothing has been guessed.';
        end if;
        return 'We could not read this bill: it has not been fully processed yet (status '
            || l_status || '), so this question cannot be answered. Nothing has been guessed.';
    end could_not_read;

    ----------------------------------------------------------------------------
    -- runs
    ----------------------------------------------------------------------------
    function create_run(p_run_type in varchar2 default 'BATCH') return number
    is
        l_id   number;
        l_type varchar2(10) := upper(trim(nvl(p_run_type, 'BATCH')));
    begin
        if l_type not in ('BATCH', 'SINGLE') then
            bd_core.raise_bd('BD-00606', 'Run type must be BATCH or SINGLE, not ' || substr(p_run_type, 1, 50) || '.');
        end if;
        insert into bd_run (run_type, status, params_json)
        values (l_type, 'QUEUED', '{}')
        returning run_id into l_id;
        commit;
        return l_id;
    end create_run;

    procedure load_templates(
        p_run_id     in number,
        p_level1_csv in clob,
        p_level2_csv in clob
    )
    is
        l_set   varchar2(100) := set_name(p_run_id);
        l_rows  bd_csv.t_rows;
        l_meta  json_object_t := json_object_t();
        l_old   varchar2(32767);
        l_obj   json_object_t;
        l_eol   varchar2(2);
        l_seen  varchar2(32767) := ',';
        l_hdr1  varchar2(4000);
        l_hdr2  varchar2(4000);

        function header_line(p_csv in clob) return varchar2 is
            l_pos  number;
        begin
            -- the first record never has quoted line breaks in a header we accept
            l_pos := dbms_lob.instr(p_csv, chr(10));
            return rtrim(rtrim(dbms_lob.substr(p_csv, case when l_pos = 0 then 4000 else least(l_pos - 1, 4000) end, 1),
                               chr(10)), chr(13));
        end header_line;
    begin
        if p_run_id is not null then
            check_run(p_run_id);
        end if;
        if p_level1_csv is null and p_level2_csv is null then
            bd_core.raise_bd('BD-00604', 'No template CSV given.');
        end if;

        -- current metadata (kept for the level not given)
        if p_run_id is null then
            l_old := bd_core.get_config(c_cfg_default);
        else
            select json_query(params_json, '$.templates' returning varchar2(4000))
              into l_old from bd_run where run_id = p_run_id;
        end if;
        if l_old is not null then
            l_meta := json_object_t.parse(l_old);
        end if;

        if p_level1_csv is not null then
            l_rows := bd_csv.parse(p_level1_csv);
            if l_rows.count < 1 or l_rows(1).count < 2
               or lower(trim(l_rows(1)(1))) <> 'bill_id' then
                bd_core.raise_bd('BD-00605', 'The Level 1 template must start with the header bill_id,json.');
            end if;
            l_hdr1 := header_line(p_level1_csv);
            l_eol  := bd_csv.detect_eol(p_level1_csv);
            delete from bd_l1_template where template_set = l_set;
            for i in 2 .. l_rows.count loop
                if l_rows(i)(1) is null then
                    bd_core.raise_bd('BD-00605', 'Level 1 template row ' || (i - 1) || ' has an empty bill_id.');
                end if;
                if instr(l_seen, ',' || l_rows(i)(1) || ',') > 0 then
                    bd_core.raise_bd('BD-00605', 'Level 1 template lists ' || l_rows(i)(1) || ' twice.');
                end if;
                l_seen := l_seen || l_rows(i)(1) || ',';
                insert into bd_l1_template (template_set, row_order, bill_code)
                values (l_set, i - 1, l_rows(i)(1));
            end loop;
            l_meta.put('l1_header', l_hdr1);
            l_meta.put('eol', bd_csv.eol_name(l_eol));
        end if;

        if p_level2_csv is not null then
            l_rows := bd_csv.parse(p_level2_csv);
            if l_rows.count < 1 or l_rows(1).count < 4
               or lower(trim(l_rows(1)(1))) <> 'bill_id'
               or lower(trim(l_rows(1)(2))) <> 'question_id' then
                bd_core.raise_bd('BD-00605',
                    'The Level 2 template must start with the header bill_id,question_id,question,answer.');
            end if;
            l_hdr2 := header_line(p_level2_csv);
            l_eol  := bd_csv.detect_eol(p_level2_csv);
            delete from bd_question_template where template_set = l_set;
            for i in 2 .. l_rows.count loop
                if l_rows(i).count < 3 or l_rows(i)(1) is null or l_rows(i)(2) is null or l_rows(i)(3) is null then
                    bd_core.raise_bd('BD-00605', 'Level 2 template row ' || (i - 1)
                        || ' needs bill_id, question_id and question.');
                end if;
                if length(l_rows(i)(2)) > 10 or length(l_rows(i)(1)) > 100 or length(l_rows(i)(3)) > 4000 then
                    bd_core.raise_bd('BD-00605', 'Level 2 template row ' || (i - 1) || ' has a value that is too long.');
                end if;
                begin
                    insert into bd_question_template (template_set, row_order, bill_code, question_id, question)
                    values (l_set, i - 1, l_rows(i)(1), l_rows(i)(2), l_rows(i)(3));
                exception
                    when dup_val_on_index then
                        bd_core.raise_bd('BD-00605', 'Level 2 template lists ' || l_rows(i)(1) || ' '
                            || l_rows(i)(2) || ' twice.');
                end;
            end loop;
            l_meta.put('l2_header', l_hdr2);
            l_meta.put('eol', bd_csv.eol_name(l_eol));
        end if;
        l_meta.put('loaded_on', to_char(systimestamp, 'YYYY-MM-DD"T"HH24:MI:SS'));

        if p_run_id is null then
            bd_core.set_config(c_cfg_default, l_meta.to_string,
                'Header lines and line ending of the DEFAULT CSV templates (set by bd_batch.load_templates).');
        else
            select params_json into l_old from bd_run where run_id = p_run_id;
            l_obj := case when l_old is null then json_object_t() else json_object_t.parse(l_old) end;
            l_obj.put('templates', l_meta);
            l_old := l_obj.to_string;
            update bd_run set params_json = l_old where run_id = p_run_id;
        end if;
        commit;
    end load_templates;

    ----------------------------------------------------------------------------
    -- job action (anonymous block; it may call only public APIs).
    -- Stored once per run in BD_RUN.params_json.job_action with the token
    -- #BILL#; a finishing job reads it back to start the next NEW bill, so no
    -- coordinator job holds a job slave for the whole run.
    ----------------------------------------------------------------------------
    function bill_job_template return varchar2
    is
    begin
        return q'[declare
    l_bill   constant number := #BILL#;
    l_run    number;
    l_err    varchar2(4000);
    l_status varchar2(20);
    l_open   pls_integer;
    l_tpl    varchar2(4000);
begin
    select run_id into l_run from bd_bill where bill_id = l_bill;
    begin
        bd_llm.ensure_apex_session;
        bd_pipeline.process_bill(l_bill, false);
        bd_llm.end_apex_session;
    exception
        when others then
            l_err := substr(sqlerrm, 1, 4000);
            rollback;
            bd_llm.end_apex_session;
            update bd_bill
               set status = 'ERROR',
                   error_code = coalesce(bd_core.code_from_error(l_err), 'BD-00608'),
                   error_message = 'The batch job could not process this bill: '
                                   || regexp_replace(l_err, '^ORA-\d+: (BD-\d{5}: )?', ''),
                   processing_finished = systimestamp
             where bill_id = l_bill and status <> 'ANSWERED';
            commit;
    end;
    update bd_run r
       set done_count  = (select count(*) from bd_bill b where b.run_id = l_run and b.status = 'ANSWERED'),
           error_count = (select count(*) from bd_bill b where b.run_id = l_run and b.status = 'ERROR')
     where run_id = l_run;
    commit;
    select status, json_value(params_json, '$.job_action' returning varchar2(4000))
      into l_status, l_tpl
      from bd_run where run_id = l_run;
    if l_status = 'RUNNING' then
        for b in (select bill_id from bd_bill where run_id = l_run and status = 'NEW' order by bill_id) loop
            begin
                dbms_scheduler.create_job(
                    job_name   => 'BD_RUN_' || l_run || '_' || b.bill_id,
                    job_type   => 'PLSQL_BLOCK',
                    job_action => replace(l_tpl, '#' || 'BILL#', to_char(b.bill_id)),
                    start_date => systimestamp,
                    enabled    => true,
                    auto_drop  => true,
                    comments   => 'Utility Bill Decoder: bill ' || b.bill_id || ' of run ' || l_run);
                exit;
            exception
                when others then
                    -- -27477: this bill already has a job (another job started it)
                    if sqlcode <> -27477 then
                        l_err := substr(sqlerrm, 1, 300);
                        update bd_bill
                           set status = 'ERROR', error_code = 'BD-00608',
                               error_message = 'The batch job for this bill could not be started: ' || l_err,
                               processing_finished = systimestamp
                         where bill_id = b.bill_id and status = 'NEW';
                        commit;
                    end if;
            end;
        end loop;
    end if;
    select count(*) into l_open
      from bd_bill where run_id = l_run and status not in ('ANSWERED', 'ERROR');
    if l_open = 0 then
        update bd_run set status = 'DONE', finished_on = systimestamp
         where run_id = l_run and status = 'RUNNING';
        commit;
    end if;
end;]';
    end bill_job_template;

    ----------------------------------------------------------------------------
    procedure start_run(
        p_run_id   in number,
        p_parallel in pls_integer default 3,
        p_async    in boolean     default true
    )
    is
        l_status  bd_run.status%type;
        l_cnt     pls_integer;
        l_par     pls_integer := least(greatest(nvl(p_parallel, 3), 1), 10);
        l_params  clob;
        l_obj     json_object_t;
        l_started pls_integer := 0;
        l_jobs    varchar2(128) := job_prefix(p_run_id) || '*';
    begin
        begin
            select status, params_json into l_status, l_params from bd_run where run_id = p_run_id for update;
        exception
            when no_data_found then
                bd_core.raise_bd('BD-00601', 'Run ' || p_run_id || ' does not exist.');
        end;
        if l_status = 'RUNNING' then
            bd_core.raise_bd('BD-00602', 'Run ' || p_run_id || ' is already running.');
        end if;
        select count(*) into l_cnt from bd_bill where run_id = p_run_id;
        if l_cnt = 0 then
            bd_core.raise_bd('BD-00603', 'Run ' || p_run_id || ' has no bills to process.');
        end if;

        l_obj := case when l_params is null then json_object_t() else json_object_t.parse(l_params) end;
        l_obj.put('parallel', l_par);
        l_obj.put('async', p_async);
        if p_async then
            l_obj.put('job_action', bill_job_template);
        else
            l_obj.remove('job_action');
        end if;
        l_params := l_obj.to_clob;

        -- bills that failed before are retried
        update bd_bill
           set status = 'NEW', error_code = null, error_message = null
         where run_id = p_run_id and status = 'ERROR';
        update bd_run
           set status = 'RUNNING', started_on = systimestamp, finished_on = null,
               total_count = l_cnt,
               done_count  = (select count(*) from bd_bill b where b.run_id = p_run_id and b.status = 'ANSWERED'),
               error_count = 0, error_code = null, error_message = null,
               job_name = case when p_async then l_jobs end,
               params_json = l_params
         where run_id = p_run_id;
        commit;

        if p_async then
            -- the first p_parallel bills; each finishing job starts the next one
            for b in (select bill_id from bd_bill
                       where run_id = p_run_id and status = 'NEW' order by bill_id) loop
                exit when l_started >= l_par;
                begin
                    dbms_scheduler.drop_job(job_prefix(p_run_id) || b.bill_id, force => true);
                exception
                    when others then null;   -- not there
                end;
                dbms_scheduler.create_job(
                    job_name   => job_prefix(p_run_id) || b.bill_id,
                    job_type   => 'PLSQL_BLOCK',
                    job_action => replace(bill_job_template, '#BILL#', to_char(b.bill_id)),
                    start_date => systimestamp,
                    enabled    => true,
                    auto_drop  => true,
                    comments   => 'Utility Bill Decoder: bill ' || b.bill_id || ' of run ' || p_run_id);
                l_started := l_started + 1;
            end loop;
            if l_started = 0 then
                -- nothing NEW (all answered already)
                update bd_run set status = 'DONE', finished_on = systimestamp where run_id = p_run_id;
                commit;
            end if;
        else
            for b in (select bill_id from bd_bill
                       where run_id = p_run_id and status = 'NEW' order by bill_id) loop
                select status into l_status from bd_run where run_id = p_run_id;
                exit when l_status <> 'RUNNING';
                bd_pipeline.process_bill(b.bill_id, false);
                update bd_run r
                   set done_count  = (select count(*) from bd_bill x where x.run_id = p_run_id and x.status = 'ANSWERED'),
                       error_count = (select count(*) from bd_bill x where x.run_id = p_run_id and x.status = 'ERROR')
                 where run_id = p_run_id;
                commit;
            end loop;
            update bd_run set status = 'DONE', finished_on = systimestamp
             where run_id = p_run_id and status = 'RUNNING';
            commit;
        end if;
    end start_run;

    ----------------------------------------------------------------------------
    function run_status_json(p_run_id in number) return clob
    is
        l_out clob;
    begin
        check_run(p_run_id);
        select json_object(
                   'run_id' value r.run_id,
                   'status' value r.status,
                   'total'  value (select count(*) from bd_bill b where b.run_id = r.run_id),
                   'done'   value (select count(*) from bd_bill b where b.run_id = r.run_id and b.status = 'ANSWERED'),
                   'errors' value (select count(*) from bd_bill b where b.run_id = r.run_id and b.status = 'ERROR'),
                   'bills'  value coalesce((select json_arrayagg(
                                              json_object(
                                                  'bill_id'       value b.bill_id,
                                                  'bill_code'     value b.bill_code,
                                                  'status'        value b.status,
                                                  'error_message' value b.error_message
                                                  null on null)
                                              order by b.bill_code, b.bill_id
                                              returning clob)
                                     from bd_bill b where b.run_id = r.run_id), to_clob('[]')) format json
                   null on null
                   returning clob)
          into l_out
          from bd_run r
         where r.run_id = p_run_id;
        return l_out;
    end run_status_json;

    ----------------------------------------------------------------------------
    -- CSVs
    ----------------------------------------------------------------------------
    function level1_csv(p_run_id in number) return clob
    is
        l_set  varchar2(100);
        l_meta t_meta;
        l_rows t_tpl_rows;
        l_csv  clob;
        l_bill number;
        l_json clob;
    begin
        check_run(p_run_id);
        l_set  := resolve_set(p_run_id, 1);
        l_meta := get_meta(l_set);
        l_rows := template_rows(p_run_id, 1, l_set);
        bd_csv.append_line(l_csv, l_meta.l1_header, l_meta.eol);
        for i in 1 .. l_rows.count loop
            l_bill := bill_for(p_run_id, l_rows(i).bill_code);
            l_json := null;
            if l_bill is not null then
                select l1_json into l_json from bd_bill where bill_id = l_bill;
            end if;
            if l_json is null or dbms_lob.getlength(l_json) = 0 then
                l_json := c_null_l1;
            end if;
            bd_csv.append_row(l_csv,
                bd_csv.fields(l_rows(i).bill_code, dbms_lob.substr(one_line(l_json), 32767, 1), p_count => 2),
                l_meta.eol);
        end loop;
        store_csv(p_run_id, 1, l_csv);
        return l_csv;
    end level1_csv;

    function level2_csv(p_run_id in number) return clob
    is
        l_set    varchar2(100);
        l_meta   t_meta;
        l_rows   t_tpl_rows;
        l_csv    clob;
        l_bill   number;
        l_answer varchar2(32767);
        l_clob   clob;
        l_prev   varchar2(100) := chr(0);
    begin
        check_run(p_run_id);
        l_set  := resolve_set(p_run_id, 2);
        l_meta := get_meta(l_set);
        l_rows := template_rows(p_run_id, 2, l_set);
        bd_csv.append_line(l_csv, l_meta.l2_header, l_meta.eol);
        for i in 1 .. l_rows.count loop
            if l_rows(i).bill_code <> l_prev then
                l_bill := bill_for(p_run_id, l_rows(i).bill_code);
                l_prev := l_rows(i).bill_code;
            end if;
            l_answer := null;
            if l_bill is not null then
                begin
                    select a.answer into l_clob
                      from bd_answer a
                     where a.bill_id = l_bill
                       and a.question_id = upper(l_rows(i).question_id)
                       and a.source in ('CANONICAL', 'POLISHED')
                     order by case a.source when 'POLISHED' then 0 else 1 end, a.answer_id desc
                     fetch first 1 row only;
                    l_answer := dbms_lob.substr(l_clob, 32767, 1);
                exception
                    when no_data_found then null;
                end;
            end if;
            if trim(l_answer) is null then
                l_answer := could_not_read(p_run_id, l_rows(i).bill_code, l_bill);
            end if;
            bd_csv.append_row(l_csv,
                bd_csv.fields(l_rows(i).bill_code, l_rows(i).question_id, l_rows(i).question, l_answer, p_count => 4),
                l_meta.eol);
        end loop;
        store_csv(p_run_id, 2, l_csv);
        return l_csv;
    end level2_csv;

    ----------------------------------------------------------------------------
    -- validator
    ----------------------------------------------------------------------------
    function validate_csv(p_run_id in number) return clob
    is
        l_checks  json_array_t := json_array_t();
        l_ok      boolean := true;
        l_csv1    clob;
        l_csv2    clob;
        l_rows1   bd_csv.t_rows;
        l_rows2   bd_csv.t_rows;
        l_set1    varchar2(100);
        l_set2    varchar2(100);
        l_meta1   t_meta;
        l_meta2   t_meta;
        l_tpl1    t_tpl_rows;
        l_tpl2    t_tpl_rows;
        l_detail  varchar2(4000);
        l_bad     pls_integer;
        l_out     json_object_t := json_object_t();

        procedure add(p_name in varchar2, p_pass in boolean, p_detail in varchar2, p_warn in boolean default false)
        is
            l_c json_object_t := json_object_t();
        begin
            l_c.put('name', p_name);
            l_c.put('status', case when p_pass then 'pass' when p_warn then 'warn' else 'fail' end);
            l_c.put('detail', substr(p_detail, 1, 1000));
            l_checks.append(l_c);
            if not p_pass and not p_warn then
                l_ok := false;
            end if;
        end add;

        function first_line(p_csv in clob) return varchar2 is
            l_pos number := dbms_lob.instr(p_csv, chr(10));
        begin
            return rtrim(rtrim(dbms_lob.substr(p_csv, case when l_pos = 0 then 4000 else least(l_pos - 1, 4000) end, 1),
                               chr(10)), chr(13));
        end first_line;

        procedure check_common(p_lvl in varchar2, p_csv in clob, p_rows in bd_csv.t_rows,
                               p_meta in t_meta, p_ncol in pls_integer)
        is
            l_cnt pls_integer := 0;
            l_emp pls_integer := 0;
            l_first varchar2(200);
        begin
            for i in 1 .. p_rows.count loop
                if p_rows(i).count <> p_ncol then
                    l_cnt := l_cnt + 1;
                    l_first := coalesce(l_first, 'record ' || i || ' has ' || p_rows(i).count || ' columns');
                end if;
                for j in 1 .. p_rows(i).count loop
                    if trim(p_rows(i)(j)) is null then
                        l_emp := l_emp + 1;
                    end if;
                end loop;
            end loop;
            add(p_lvl || '_column_count', l_cnt = 0,
                case when l_cnt = 0 then 'every record has ' || p_ncol || ' columns' else l_first end);
            add(p_lvl || '_no_empty_cells', l_emp = 0, l_emp || ' empty cell(s)');
            add(p_lvl || '_round_trip',
                dbms_lob.compare(bd_csv.to_csv(p_rows, p_meta.eol), p_csv) = 0,
                'parse + rewrite with RFC-4180 quoting gives the same text');
            add(p_lvl || '_line_ending', bd_csv.detect_eol(p_csv) = p_meta.eol,
                'template uses ' || bd_csv.eol_name(p_meta.eol) || ', file uses ' || bd_csv.eol_name(bd_csv.detect_eol(p_csv)));
            add(p_lvl || '_no_bom', dbms_lob.substr(p_csv, 1, 1) <> unistr('\FEFF'), 'UTF-8 without BOM');
        end check_common;

        function check_types(p_obj in json_object_t, p_err out varchar2) return boolean
        is
            l_el   json_element_t;
            l_arr  json_array_t;
            l_item json_object_t;
            l_k    varchar2(30);
            l_s    varchar2(4000);
        begin
            for k in 1 .. c_l1_keys.count loop
                l_k  := c_l1_keys(k);
                l_el := p_obj.get(l_k);
                if l_el is null or l_el.is_null then
                    continue;
                end if;
                if l_k in ('provider', 'tariff', 'bill_month', 'reading_date', 'issue_date', 'due_date') then
                    if not l_el.is_string then
                        p_err := l_k || ' is not a string'; return false;
                    end if;
                    l_s := p_obj.get_string(l_k);
                    if l_k = 'provider' and l_s not in ('KE', 'LESCO', 'IESCO') then
                        p_err := 'provider ' || l_s || ' is not KE/LESCO/IESCO'; return false;
                    elsif l_k = 'bill_month' and not regexp_like(l_s, '^\d{4}-\d{2}$') then
                        p_err := 'bill_month ' || l_s || ' is not YYYY-MM'; return false;
                    elsif l_k in ('reading_date', 'issue_date', 'due_date') and not regexp_like(l_s, '^\d{4}-\d{2}-\d{2}$') then
                        p_err := l_k || ' ' || l_s || ' is not YYYY-MM-DD'; return false;
                    end if;
                elsif l_k in ('charges', 'taxes') then
                    if not l_el.is_array then
                        p_err := l_k || ' is not a list'; return false;
                    end if;
                    l_arr := treat(l_el as json_array_t);
                    for i in 0 .. l_arr.get_size - 1 loop
                        if not l_arr.get(i).is_object then
                            p_err := l_k || '[' || i || '] is not an object'; return false;
                        end if;
                        l_item := treat(l_arr.get(i) as json_object_t);
                        if l_item.get('amount') is null or not l_item.get('amount').is_number then
                            p_err := l_k || '[' || i || '].amount is not a number'; return false;
                        end if;
                        l_s := l_item.get_string('type');
                        if (l_k = 'charges' and nvl(l_s, '?') not in
                                ('energy','fixed','fpa','quarterly_adjustment','surcharge','meter_rent','subsidy','other'))
                           or (l_k = 'taxes' and nvl(l_s, '?') not in
                                ('gst','electricity_duty','income_tax','municipal_tax','other_tax')) then
                            p_err := l_k || '[' || i || '].type ' || l_s || ' is not allowed'; return false;
                        end if;
                    end loop;
                elsif not l_el.is_number then
                    p_err := l_k || ' is not a number'; return false;
                end if;
            end loop;
            return true;
        end check_types;
    begin
        check_run(p_run_id);
        l_csv1  := level1_csv(p_run_id);
        l_csv2  := level2_csv(p_run_id);
        l_set1  := resolve_set(p_run_id, 1);
        l_set2  := resolve_set(p_run_id, 2);
        l_meta1 := get_meta(l_set1);
        l_meta2 := get_meta(l_set2);
        l_tpl1  := template_rows(p_run_id, 1, l_set1);
        l_tpl2  := template_rows(p_run_id, 2, l_set2);

        add('template_set', l_set1 is not null and l_set2 is not null,
            'level1: ' || nvl(l_set1, 'none (run bills)') || ', level2: ' || nvl(l_set2, 'none (run bills)'),
            p_warn => true);

        -- parse
        begin
            l_rows1 := bd_csv.parse(l_csv1);
            l_rows2 := bd_csv.parse(l_csv2);
            add('parse', true, 'both files parse as RFC-4180 CSV');
        exception
            when others then
                add('parse', false, regexp_replace(sqlerrm, '^ORA-\d+: ', ''));
                l_out.put('ok', false);
                l_out.put('checks', l_checks);
                return l_out.to_clob;
        end;

        -- level 1
        check_common('level1', l_csv1, l_rows1, l_meta1, 2);
        add('level1_header_matches_template', first_line(l_csv1) = l_meta1.l1_header, l_meta1.l1_header);
        add('level1_row_count', l_rows1.count - 1 = l_tpl1.count,
            (l_rows1.count - 1) || '/' || l_tpl1.count || ' rows');
        l_bad := 0; l_detail := null;
        for i in 1 .. l_tpl1.count loop
            if not l_rows1.exists(i + 1) or l_rows1(i + 1)(1) is null
               or l_rows1(i + 1)(1) <> l_tpl1(i).bill_code then
                l_bad := l_bad + 1;
                l_detail := coalesce(l_detail, 'row ' || i || ' should be ' || l_tpl1(i).bill_code);
            end if;
        end loop;
        add('level1_order', l_bad = 0, nvl(l_detail, 'bill_id values byte-exact, in template order'));

        declare
            l_parse_bad pls_integer := 0;
            l_key_bad   pls_integer := 0;
            l_type_bad  pls_integer := 0;
            l_line_bad  pls_integer := 0;
            l_d1 varchar2(1000); l_d2 varchar2(1000); l_d3 varchar2(1000);
            l_obj  json_object_t;
            l_keys json_key_list;
            l_err  varchar2(1000);
        begin
            for i in 2 .. l_rows1.count loop
                if not l_rows1(i).exists(2) or l_rows1(i)(2) is null then
                    l_parse_bad := l_parse_bad + 1;
                    continue;
                end if;
                if instr(l_rows1(i)(2), chr(10)) > 0 or instr(l_rows1(i)(2), chr(13)) > 0 then
                    l_line_bad := l_line_bad + 1;
                end if;
                begin
                    l_obj := json_object_t.parse(l_rows1(i)(2));
                exception
                    when others then
                        l_parse_bad := l_parse_bad + 1;
                        l_d1 := coalesce(l_d1, l_rows1(i)(1) || ': not a JSON object');
                        continue;
                end;
                l_keys := l_obj.get_keys;
                if l_keys.count <> c_l1_keys.count then
                    l_key_bad := l_key_bad + 1;
                    l_d2 := coalesce(l_d2, l_rows1(i)(1) || ': ' || l_keys.count || ' keys');
                else
                    for k in 1 .. c_l1_keys.count loop
                        if l_keys(k) <> c_l1_keys(k) then
                            l_key_bad := l_key_bad + 1;
                            l_d2 := coalesce(l_d2, l_rows1(i)(1) || ': key ' || k || ' is ' || l_keys(k)
                                                   || ', expected ' || c_l1_keys(k));
                            exit;
                        end if;
                    end loop;
                end if;
                if not check_types(l_obj, l_err) then
                    l_type_bad := l_type_bad + 1;
                    l_d3 := coalesce(l_d3, l_rows1(i)(1) || ': ' || l_err);
                end if;
            end loop;
            add('level1_json_parses', l_parse_bad = 0, nvl(l_d1, 'every json cell is a JSON object'));
            add('level1_json_one_line', l_line_bad = 0, 'no line breaks inside a json cell');
            add('level1_json_18_keys_in_order', l_key_bad = 0, nvl(l_d2, '18 keys in the contract order'));
            add('level1_json_types', l_type_bad = 0, nvl(l_d3, 'numbers are JSON numbers, dates and enums well formed'));
        end;

        -- level 2
        check_common('level2', l_csv2, l_rows2, l_meta2, 4);
        add('level2_header_matches_template', first_line(l_csv2) = l_meta2.l2_header, l_meta2.l2_header);
        add('level2_row_count', l_rows2.count - 1 = l_tpl2.count,
            (l_rows2.count - 1) || '/' || l_tpl2.count || ' rows');
        l_bad := 0; l_detail := null;
        for i in 1 .. l_tpl2.count loop
            if not l_rows2.exists(i + 1) or l_rows2(i + 1).count < 3
               or nvl(l_rows2(i + 1)(1), chr(0)) <> l_tpl2(i).bill_code
               or nvl(l_rows2(i + 1)(2), chr(0)) <> l_tpl2(i).question_id
               or nvl(l_rows2(i + 1)(3), chr(0)) <> l_tpl2(i).question then
                l_bad := l_bad + 1;
                l_detail := coalesce(l_detail, 'row ' || i || ' should be ' || l_tpl2(i).bill_code || ' '
                                               || l_tpl2(i).question_id);
            end if;
        end loop;
        add('level2_keys_exact', l_bad = 0,
            nvl(l_detail, 'bill_id, question_id and question byte-exact, in template order'));

        -- both files list the same bills in the same order
        declare
            l_b1 varchar2(32767) := ',';
            l_b2 varchar2(32767) := ',';
        begin
            for i in 2 .. l_rows1.count loop
                l_b1 := l_b1 || l_rows1(i)(1) || ',';
            end loop;
            for i in 2 .. l_rows2.count loop
                if instr(l_b2, ',' || l_rows2(i)(1) || ',') = 0 then
                    l_b2 := l_b2 || l_rows2(i)(1) || ',';
                end if;
            end loop;
            add('same_bills', l_b1 = l_b2, 'level1 and level2 cover the same bills in the same order', p_warn => true);
        end;

        l_out.put('ok', l_ok);
        l_out.put('checks', l_checks);
        return l_out.to_clob;
    end validate_csv;

    ----------------------------------------------------------------------------
    procedure cancel_run(p_run_id in number)
    is
        l_like varchar2(100) := job_like(p_run_id);
    begin
        check_run(p_run_id);
        update bd_run
           set status = 'CANCELLED', finished_on = systimestamp
         where run_id = p_run_id and status in ('QUEUED', 'RUNNING');
        commit;
        for j in (select job_name, state from user_scheduler_jobs
                   where job_name like l_like escape '\') loop
            begin
                if j.state = 'RUNNING' then
                    dbms_scheduler.stop_job(j.job_name, force => true);
                end if;
            exception
                when others then null;
            end;
            begin
                dbms_scheduler.drop_job(j.job_name, force => true);
            exception
                when others then null;
            end;
        end loop;
        update bd_bill
           set status = 'ERROR', error_code = 'BD-00607',
               error_message = 'Processing was cancelled before this bill finished.',
               processing_finished = systimestamp
         where run_id = p_run_id
           and status in ('EXTRACTING', 'EXTRACTED', 'VALIDATED', 'ANSWERING');
        update bd_run r
           set done_count  = (select count(*) from bd_bill b where b.run_id = p_run_id and b.status = 'ANSWERED'),
               error_count = (select count(*) from bd_bill b where b.run_id = p_run_id and b.status = 'ERROR')
         where run_id = p_run_id;
        commit;
    end cancel_run;

end bd_batch;
/
