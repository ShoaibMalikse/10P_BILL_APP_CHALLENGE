create or replace package body bd_ui as

    c_generic constant varchar2(300) :=
        'Something went wrong while processing your request. Please try again; if it keeps happening, contact the administrator.';

    ----------------------------------------------------------------------------
    -- small helpers
    ----------------------------------------------------------------------------
    function e(p_text in varchar2) return varchar2 is
    begin
        return apex_escape.html(p_text);
    end e;

    function dash return varchar2 is
    begin
        return unistr('\2014');
    end dash;

    function pkr(p_amount in number) return varchar2 is
    begin
        if p_amount is null then
            return dash;
        end if;
        return 'PKR ' || trim(to_char(p_amount, 'FM999G999G999G990D00', 'NLS_NUMERIC_CHARACTERS=''.,'''));
    end pkr;

    function num_txt(p_num in number) return varchar2 is
    begin
        if p_num is null then
            return dash;
        end if;
        -- FM format keeps the decimal point for whole numbers ("901."): strip it
        return rtrim(trim(to_char(p_num, 'FM999G999G999G990D99', 'NLS_NUMERIC_CHARACTERS=''.,''')), '.');
    end num_txt;

    function type_label(p_type in varchar2) return varchar2 is
    begin
        if p_type is null then
            return dash;
        end if;
        return case lower(p_type)
                   when 'fpa' then 'FPA'
                   when 'gst' then 'GST'
                   when 'ptv' then 'PTV'
                   else initcap(replace(p_type, '_', ' '))
               end;
    end type_label;

    function txt(p_val in varchar2) return varchar2 is
    begin
        return case when p_val is null then dash else e(p_val) end;
    end txt;

    -- Background jobs open an APEX session for BD_CONFIG.APP_ID (needed for the Web
    -- Credential). The app can get a different ID on import (e.g. on apex.oracle.com),
    -- so the running app writes its own ID there before it starts a job.
    procedure sync_app_id is
    begin
        if apex_application.g_flow_id is not null
           and nvl(bd_core.get_config('APP_ID'), '-') <> to_char(apex_application.g_flow_id) then
            bd_core.set_config('APP_ID', to_char(apex_application.g_flow_id));
            commit;
        end if;
    end sync_app_id;

    procedure emit(p_obj in json_object_t) is
        l_clob clob := p_obj.to_clob;
        l_len  pls_integer := dbms_lob.getlength(l_clob);
        l_pos  pls_integer := 1;
    begin
        owa_util.mime_header('application/json', true, 'utf-8');
        while l_pos <= l_len loop
            htp.prn(dbms_lob.substr(l_clob, 8000, l_pos));
            l_pos := l_pos + 8000;
        end loop;
    end emit;

    procedure fail(p_message in varchar2) is
        l_o json_object_t := json_object_t();
    begin
        l_o.put('ok', false);
        l_o.put('code', error_code_of(p_message));
        l_o.put('message', friendly_error(p_message));
        emit(l_o);
    end fail;

    function join_chunks(p_arr in apex_application_global.vc_arr2) return clob is
        l_clob clob;
    begin
        dbms_lob.createtemporary(l_clob, true);
        for i in 1 .. p_arr.count loop
            if p_arr(i) is not null then
                dbms_lob.writeappend(l_clob, length(p_arr(i)), p_arr(i));
            end if;
        end loop;
        return l_clob;
    end join_chunks;

    function badge_for(p_status in varchar2) return varchar2 is
    begin
        return case
                   when p_status in ('ANSWERED', 'VALIDATED') then '<span class="bd-badge bd-badge--ok">Ready</span>'
                   when p_status = 'ERROR' then '<span class="bd-badge bd-badge--danger">Failed</span>'
                   else '<span class="bd-badge bd-badge--warn">Processing</span>'
               end;
    end badge_for;

    ----------------------------------------------------------------------------
    -- errors
    ----------------------------------------------------------------------------
    function error_code_of(p_message in varchar2) return varchar2 is
    begin
        return regexp_substr(p_message, 'BD-\d{5}');
    end error_code_of;

    function friendly_error(p_message in varchar2) return varchar2 is
        l_code varchar2(20) := error_code_of(p_message);
        l_txt  varchar2(4000);
    begin
        if l_code is null then
            return c_generic;
        end if;
        l_txt := regexp_substr(p_message, l_code || ':?\s*(.*)$', 1, 1, 'n', 1);
        l_txt := trim(regexp_replace(l_txt, '\s*(ORA|PLS)-\d{4,5}.*$', '', 1, 1, 'n'));
        if l_txt is null then
            return c_generic || ' (' || l_code || ')';
        end if;
        return substr(l_txt, 1, 600) || ' (' || l_code || ')';
    end friendly_error;

    function apex_error_handler(p_error in apex_error.t_error) return apex_error.t_error_result is
        l_result apex_error.t_error_result;
        l_msg    varchar2(32000);
    begin
        l_result := apex_error.init_error_result(p_error => p_error);
        l_msg := coalesce(p_error.ora_sqlerrm, p_error.message);
        if p_error.is_internal_error or p_error.ora_sqlcode is not null
           or regexp_like(p_error.message, '(ORA|PLS)-\d{4,5}') then
            apex_debug.error('bd_ui error: %s', substr(l_msg, 1, 3000));
            l_result.message := friendly_error(l_msg);
            l_result.additional_info := null;
        end if;
        return l_result;
    end apex_error_handler;

    ----------------------------------------------------------------------------
    -- URLs
    ----------------------------------------------------------------------------
    function bill_url(p_bill_id in number) return varchar2 is
    begin
        return apex_page.get_url(p_page => 2, p_items => 'P2_BILL_ID', p_values => to_char(p_bill_id));
    end bill_url;

    function ask_url(p_bill_id in number) return varchar2 is
    begin
        return apex_page.get_url(p_page => 3, p_items => 'P3_BILL_ID', p_values => to_char(p_bill_id));
    end ask_url;

    ----------------------------------------------------------------------------
    -- AJAX callbacks
    ----------------------------------------------------------------------------
    procedure ajax_upload_part is
        l_kind varchar2(10) := upper(substr(apex_application.g_x01, 1, 10));
        l_b64  clob;
        l_blob blob;
        l_o    json_object_t := json_object_t();
    begin
        if upper(apex_application.g_x02) = 'RESET' then
            apex_collection.create_or_truncate_collection(c_upload_collection);
            l_o.put('ok', true);
            emit(l_o);
            return;
        end if;
        if not apex_collection.collection_exists(c_upload_collection) then
            apex_collection.create_collection(c_upload_collection);
        end if;
        if l_kind not in ('ORIG', 'PROC', 'TILE1', 'TILE2') or apex_application.g_f01.count = 0 then
            bd_core.raise_bd('BD-00701', 'The image data did not arrive. Please try the upload again.');
        end if;
        for m in (select seq_id from apex_collections
                   where collection_name = c_upload_collection and c001 = l_kind) loop
            apex_collection.delete_member(c_upload_collection, m.seq_id);
        end loop;
        l_b64  := replace(replace(join_chunks(apex_application.g_f01), chr(10)), chr(13));
        l_blob := apex_web_service.clobbase642blob(l_b64);
        apex_collection.add_member(p_collection_name => c_upload_collection,
                                   p_c001 => l_kind, p_blob001 => l_blob);
        l_o.put('ok', true);
        emit(l_o);
    exception
        when others then
            fail(sqlerrm);
    end ajax_upload_part;

    function part(p_kind in varchar2) return blob is
        l_blob blob;
    begin
        select blob001 into l_blob
          from apex_collections
         where collection_name = c_upload_collection and c001 = p_kind and rownum = 1;
        return l_blob;
    exception
        when no_data_found then
            return null;
    end part;

    procedure ajax_create_bill is
        l_orig blob := part('ORIG');
        l_proc blob := part('PROC');
        l_id   number;
        l_code bd_bill.bill_code%type;
        l_o    json_object_t := json_object_t();
        l_run  number := to_number(apex_application.g_x03 default null on conversion error);
    begin
        sync_app_id;
        if l_orig is null then
            l_orig := l_proc;
        end if;
        l_id := bd_pipeline.create_bill(
                    p_file_name  => apex_application.g_x01,
                    p_mime_type  => apex_application.g_x02,
                    p_image      => l_orig,
                    p_run_id     => l_run,
                    p_image_proc => l_proc,
                    p_tile1      => part('TILE1'),
                    p_tile2      => part('TILE2'));
        commit;
        apex_collection.create_or_truncate_collection(c_upload_collection);
        select bill_code into l_code from bd_bill where bill_id = l_id;
        if apex_application.g_x04 = 'Y' then
            dbms_scheduler.create_job(
                job_name   => 'BD_BILL_' || l_id,
                job_type   => 'PLSQL_BLOCK',
                -- on failure keep the real Oracle error (after the user-facing sentence) for diagnosis
                job_action => 'declare e varchar2(3000); begin bd_llm.ensure_apex_session; bd_pipeline.process_bill('
                              || l_id || ', false); bd_llm.end_apex_session; exception when others then '
                              || 'e := substr(sqlerrm || '' '' || dbms_utility.format_error_backtrace, 1, 3000); '
                              || 'update bd_bill set status = ''ERROR'', error_code = ''BD-00702'', '
                              || 'error_message = ''The background job could not process this bill. Please upload it again. Details: '' || e '
                              || 'where bill_id = ' || l_id || ' and status <> ''ANSWERED''; commit; end;',
                start_date => systimestamp,
                enabled    => true,
                auto_drop  => true,
                comments   => 'Utility Bill Decoder: bill ' || l_id);
        end if;
        l_o.put('ok', true);
        l_o.put('bill_id', l_id);
        l_o.put('bill_code', l_code);
        l_o.put('detail_url', bill_url(l_id));
        emit(l_o);
    exception
        when others then
            fail(sqlerrm);
    end ajax_create_bill;

    procedure ajax_bill_status is
        l_id number := to_number(apex_application.g_x01);
        l_o  json_object_t := json_object_t();
    begin
        l_o.put('ok', true);
        l_o.put('detail_url', bill_url(l_id));
        l_o.put('bill', json_element_t.parse(bd_pipeline.bill_status_json(l_id)));
        emit(l_o);
    exception
        when others then
            fail(sqlerrm);
    end ajax_bill_status;

    procedure ajax_image is
        l_id   number := to_number(apex_application.g_x01);
        l_img  blob;
        l_proc blob;
        l_mime varchar2(100);
        l_o    json_object_t := json_object_t();
        l_b64  clob;
    begin
        select image, image_proc, mime_type into l_img, l_proc, l_mime from bd_bill where bill_id = l_id;
        if l_proc is not null and (l_img is null or dbms_lob.getlength(l_img) > 4000000) then
            l_img  := l_proc;
            l_mime := 'image/jpeg';
        end if;
        if l_img is null then
            bd_core.raise_bd('BD-00703', 'There is no image stored for this bill.');
        end if;
        l_b64 := replace(replace(apex_web_service.blob2clobbase64(l_img), chr(10)), chr(13));
        l_o.put('ok', true);
        l_o.put('src', 'data:' || l_mime || ';base64,' || l_b64);
        emit(l_o);
    exception
        when others then
            fail(sqlerrm);
    end ajax_image;

    procedure ajax_ask is
        l_o json_object_t := json_object_t();
    begin
        l_o.put('ok', true);
        l_o.put('result', json_element_t.parse(
                    bd_pipeline.ask(to_number(apex_application.g_x01), substr(apex_application.g_x02, 1, 2000))));
        emit(l_o);
    exception
        when others then
            fail(sqlerrm);
    end ajax_ask;

    procedure ajax_run_create is
        l_id number;
        l_o  json_object_t := json_object_t();
        l_t1 clob;
        l_t2 clob;
    begin
        l_id := bd_batch.create_run('BATCH');
        if apex_application.g_f01.count > 0 and apex_application.g_f02.count > 0 then
            l_t1 := join_chunks(apex_application.g_f01);
            l_t2 := join_chunks(apex_application.g_f02);
            bd_batch.load_templates(l_id, l_t1, l_t2);
        end if;
        commit;
        l_o.put('ok', true);
        l_o.put('run_id', l_id);
        emit(l_o);
    exception
        when others then
            fail(sqlerrm);
    end ajax_run_create;

    procedure ajax_run_start is
        l_o json_object_t := json_object_t();
    begin
        sync_app_id;
        bd_batch.start_run(to_number(apex_application.g_x01), 3, true);
        l_o.put('ok', true);
        emit(l_o);
    exception
        when others then
            fail(sqlerrm);
    end ajax_run_start;

    procedure ajax_run_status is
        l_o json_object_t := json_object_t();
    begin
        l_o.put('ok', true);
        l_o.put('run', json_element_t.parse(bd_batch.run_status_json(to_number(apex_application.g_x01))));
        emit(l_o);
    exception
        when others then
            fail(sqlerrm);
    end ajax_run_status;

    procedure ajax_run_validate is
        l_run number := to_number(apex_application.g_x01);
        l_o   json_object_t := json_object_t();
        l_tmp clob;
    begin
        l_tmp := bd_batch.level1_csv(l_run);
        l_tmp := bd_batch.level2_csv(l_run);
        l_o.put('ok', true);
        l_o.put('validation', json_element_t.parse(bd_batch.validate_csv(l_run)));
        emit(l_o);
    exception
        when others then
            fail(sqlerrm);
    end ajax_run_validate;

    procedure ajax_csv is
        l_run number := to_number(apex_application.g_x02);
        l_o   json_object_t := json_object_t();
    begin
        l_o.put('ok', true);
        if apex_application.g_x01 = '1' then
            l_o.put('filename', 'level1.csv');
            l_o.put('csv', bd_batch.level1_csv(l_run));
        else
            l_o.put('filename', 'level2.csv');
            l_o.put('csv', bd_batch.level2_csv(l_run));
        end if;
        emit(l_o);
    exception
        when others then
            fail(sqlerrm);
    end ajax_csv;

    procedure ajax_ping is
        l_o json_object_t := json_object_t();
    begin
        l_o.put('ok', true);
        l_o.put('preflight', bd_llm.preflight);
        l_o.put('ping', bd_llm.ping);
        emit(l_o);
    exception
        when others then
            fail(sqlerrm);
    end ajax_ping;

    procedure ajax_delete_failed is
        l_o json_object_t := json_object_t();
    begin
        delete from bd_bill where status = 'ERROR';
        l_o.put('ok', true);
        l_o.put('deleted', sql%rowcount);
        commit;
        emit(l_o);
    exception
        when others then
            rollback;
            fail(sqlerrm);
    end ajax_delete_failed;

    procedure ajax_set_provider is
        l_o json_object_t := json_object_t();
    begin
        bd_llm.set_provider(lower(apex_application.g_x01));
        l_o.put('ok', true);
        l_o.put('provider', bd_llm.current_provider);
        emit(l_o);
    exception
        when others then
            fail(sqlerrm);
    end ajax_set_provider;

    ----------------------------------------------------------------------------
    -- HTML renderers
    ----------------------------------------------------------------------------
    function preflight_banner_html return clob is
        l_json  clob;
        l_ok    varchar2(10);
        l_cred  varchar2(500);
    begin
        l_json := bd_pipeline.preflight_json;
        l_ok   := json_value(l_json, '$.ok');
        if l_ok = 'true' then
            return null;
        end if;
        l_cred := json_value(l_json, '$.credential');
        return '<div class="bd-alert bd-alert--warn" role="alert"><span class="fa fa-exclamation-triangle" aria-hidden="true"></span>'
            || '<div><strong>The AI service is not ready.</strong> Uploads cannot be read until it is configured'
            || case when l_cred is not null then ' (' || e(l_cred) || ')' end
            || '. Ask the administrator to check the Admin page.</div></div>';
    exception
        when others then
            return '<div class="bd-alert bd-alert--warn" role="alert"><div><strong>The AI service status could not be checked.</strong></div></div>';
    end preflight_banner_html;

    function recent_bills_html(p_limit in number default 12) return clob is
        l   clob;
        l_n pls_integer := 0;
    begin
        l := '<ul class="bd-cards" aria-label="Recent bills">';
        for r in (select * from (
                    select bill_id, bill_code, provider, status, error_message,
                           json_value(l1_json, '$.bill_month') bill_month,
                           json_value(l1_json, '$.payable_within_due_date' returning number) payable,
                           created_on
                      from bd_bill where bill_code not like 'FX!_%' escape '!' and bill_code not like 'TRAIN!_%' escape '!' order by bill_id desc)
                   where rownum <= p_limit) loop
            l_n := l_n + 1;
            l := l || '<li><a class="bd-card bd-card--interactive bd-billcard" href="' || e(bill_url(r.bill_id)) || '">'
                || '<span class="bd-card__title">' || e(r.bill_code) || '</span>'
                || badge_for(r.status)
                || '<span class="bd-card__meta">' || txt(r.provider) || ' &middot; ' || txt(r.bill_month) || '</span>'
                || '<span class="bd-billcard__amount bd-num">' || e(pkr(r.payable)) || '</span>'
                || '<span class="bd-card__meta">' || to_char(r.created_on, 'DD Mon YYYY HH24:MI') || '</span>'
                || '</a></li>';
        end loop;
        if l_n = 0 then
            return '<div class="bd-placeholder"><span class="bd-placeholder__icon fa fa-clock-o" aria-hidden="true"></span>'
                || '<div><h2 class="bd-placeholder__title">No bills yet</h2>'
                || '<p class="bd-muted">Upload a bill above and it will appear here.</p></div></div>';
        end if;
        return l || '</ul>';
    end recent_bills_html;

    function bill_detail_html(p_bill_id in number) return clob is
        l       clob;
        l_id    number := p_bill_id;
        l_code  bd_bill.bill_code%type;
        l_prov  bd_bill.provider%type;
        l_stat  bd_bill.status%type;
        l_emsg  bd_bill.error_message%type;
        l_l1    clob;
        l_flags clob;
        l_n     pls_integer;
        l_pretty varchar2(32000);
        type t_map is table of varchar2(20) index by varchar2(100);
        l_chk   t_map;

        function chip(p_check in varchar2) return varchar2 is
        begin
            if not l_chk.exists(p_check) then
                return null;
            end if;
            return case when l_chk(p_check) = 'pass'
                        then '<span class="bd-badge bd-badge--ok" title="Check passed"><span class="fa fa-check" aria-hidden="true"></span> Checked</span>'
                        else '<span class="bd-badge bd-badge--warn" title="Check needs review"><span class="fa fa-exclamation-triangle" aria-hidden="true"></span> Review</span>'
                   end;
        end chip;

        function stat(p_label in varchar2, p_value in varchar2, p_hint in varchar2,
                      p_mod in varchar2 default null, p_extra in varchar2 default null) return varchar2 is
        begin
            return '<div class="bd-stat' || p_mod || '" role="listitem"><span class="bd-stat__label">' || p_label
                || '</span><span class="bd-stat__value bd-num"' || p_extra || '>' || p_value
                || '</span><span class="bd-stat__hint">' || p_hint || '</span></div>';
        end stat;

        function dd(p_label in varchar2, p_value in varchar2) return varchar2 is
        begin
            return '<div class="bd-kv__row"><dt>' || p_label || '</dt><dd class="bd-num">' || p_value || '</dd></div>';
        end dd;
    begin
        if l_id is null then
            select max(bill_id) into l_id from bd_bill where bill_code not like 'FX!_%' escape '!' and bill_code not like 'TRAIN!_%' escape '!';
        end if;
        if l_id is null then
            return '<div class="bd-placeholder"><span class="bd-placeholder__icon fa fa-file-image-o" aria-hidden="true"></span>'
                || '<div><h2 class="bd-placeholder__title">No bill selected</h2><p class="bd-muted">Upload a bill on the '
                || '<a href="' || e(apex_page.get_url(p_page => 1)) || '">Upload page</a> to see its breakdown here.</p></div></div>';
        end if;
        begin
            select bill_code, provider, status, error_message, l1_json, flags_json
              into l_code, l_prov, l_stat, l_emsg, l_l1, l_flags
              from bd_bill where bill_id = l_id;
        exception
            when no_data_found then
                return '<div class="bd-alert bd-alert--danger" role="alert"><div><strong>That bill was not found.</strong> '
                    || '<a href="' || e(apex_page.get_url(p_page => 1)) || '">Go to the Upload page</a>.</div></div>';
        end;

        -- header
        l := '<div class="bd-billhead"><h2 class="bd-billhead__title">' || e(l_code) || '</h2>' || badge_for(l_stat)
          || '<span class="bd-muted">' || txt(l_prov) || '</span>'
          || '<a class="bd-btn bd-btn--ghost" href="' || e(ask_url(l_id)) || '"><span class="fa fa-comments-o" aria-hidden="true"></span> Ask about this bill</a></div>';

        if l_stat = 'ERROR' then
            l := l || '<div class="bd-alert bd-alert--danger" role="alert"><span class="fa fa-exclamation-circle" aria-hidden="true"></span>'
                || '<div><strong>This bill could not be processed.</strong> '
                || e(case when l_emsg is null then c_generic else friendly_error(l_emsg) end)
                || ' <a href="' || e(apex_page.get_url(p_page => 1)) || '">Upload it again</a> or try another image.</div></div>';
        elsif l_stat not in ('ANSWERED', 'VALIDATED') then
            l := l || '<div class="bd-progress" role="status" aria-live="polite" data-bd-widget="poll" data-bd-bill="' || l_id
                || '"><span class="fa fa-circle-o-notch fa-spin" aria-hidden="true"></span> <span data-bd-step>Working on this bill</span>'
                || '<span class="bd-muted"> - this takes up to a minute. The page updates by itself.</span></div>';
        end if;

        l := l || '<div class="bd-detail">';

        -- left: image viewer
        l := l || '<section class="bd-detail__image" aria-label="Bill image"><div class="bd-viewer" data-bd-widget="viewer" data-bd-bill="' || l_id || '">'
            || '<div class="bd-viewer__bar" role="toolbar" aria-label="Image controls">'
            || '<button type="button" class="bd-btn bd-btn--ghost" data-bd-zoom="in" aria-label="Zoom in"><span class="fa fa-search-plus" aria-hidden="true"></span></button>'
            || '<button type="button" class="bd-btn bd-btn--ghost" data-bd-zoom="out" aria-label="Zoom out"><span class="fa fa-search-minus" aria-hidden="true"></span></button>'
            || '<button type="button" class="bd-btn bd-btn--ghost" data-bd-zoom="rotate" aria-label="Rotate"><span class="fa fa-rotate-right" aria-hidden="true"></span></button>'
            || '<button type="button" class="bd-btn bd-btn--ghost" data-bd-zoom="reset" aria-label="Reset view"><span class="fa fa-compress" aria-hidden="true"></span></button>'
            || '</div><div class="bd-viewer__stage"><p class="bd-muted bd-viewer__msg" role="status">Loading image...</p>'
            || '<img class="bd-viewer__img" alt="Uploaded bill image" hidden></div></div></section>';

        -- right: data
        l := l || '<div class="bd-detail__data">';

        if l_l1 is null then
            if l_stat <> 'ERROR' then
                l := l || '<div class="bd-placeholder"><span class="bd-placeholder__icon fa fa-hourglass-half" aria-hidden="true"></span>'
                    || '<div><h3 class="bd-placeholder__title">Details are not available yet</h3>'
                    || '<p class="bd-muted">The extracted values appear here once the bill has been read.</p></div></div>';
            end if;
        else
            -- validation map
            for c in (select id, status from json_table(l_flags, '$.checks[*]'
                          columns (id varchar2(100) path '$.id', status varchar2(20) path '$.status'))) loop
                l_chk(c.id) := c.status;
            end loop;

            for s in (select json_value(l_l1, '$.payable_within_due_date' returning number) pw,
                             json_value(l_l1, '$.payable_after_due_date' returning number) pa,
                             json_value(l_l1, '$.units_consumed' returning number) u,
                             json_value(l_l1, '$.due_date') dd,
                             json_value(l_l1, '$.current_bill' returning number) cb,
                             json_value(l_l1, '$.arrears' returning number) ar,
                             json_value(l_l1, '$.bill_month') bm,
                             json_value(l_l1, '$.reading_date') rd,
                             json_value(l_l1, '$.issue_date') idt,
                             json_value(l_l1, '$.previous_reading' returning number) pr,
                             json_value(l_l1, '$.current_reading' returning number) cr,
                             json_value(l_l1, '$.tariff') tf,
                             json_value(l_l1, '$.sanctioned_load_kw' returning number) sl,
                             json_value(l_l1, '$.total_charges' returning number) tc,
                             json_value(l_l1, '$.total_taxes' returning number) tt
                        from dual) loop
                l := l || '<div class="bd-grid bd-grid--stats" role="list" aria-label="Bill summary">'
                    || stat('Payable within due date', e(pkr(s.pw)), 'As printed on the bill')
                    || stat('Due date', txt(s.dd),
                            case when nvl(s.pw, 0) > 0 then '<span data-bd-countdown="' || e(s.dd) || '">&nbsp;</span>'
                                 else 'Nothing to pay on this bill' end, ' bd-stat--accent')
                    || stat('Units consumed', e(num_txt(s.u)) || ' kWh', 'This billing month', ' bd-stat--ok')
                    || stat('Payable after due date', e(pkr(s.pa)), 'Highest late amount', ' bd-stat--warn')
                    || '</div>';

                l := l || '<h3 class="bd-h3">Dates and readings</h3><dl class="bd-kv">'
                    || dd('Billing month', txt(s.bm)) || dd('Reading date', txt(s.rd)) || dd('Issue date', txt(s.idt))
                    || dd('Previous reading', e(num_txt(s.pr))) || dd('Current reading', e(num_txt(s.cr)))
                    || dd('Tariff', txt(s.tf)) || dd('Sanctioned load', case when s.sl is null then dash else e(num_txt(s.sl)) || ' kW' end)
                    || dd('Current bill', e(pkr(s.cb))) || dd('Arrears', e(pkr(s.ar)))
                    || '</dl>';

                -- charges
                l := l || '<h3 class="bd-h3">Charges ' || chip('charges_sum') || '</h3>'
                    || '<div class="bd-tablewrap"><table class="bd-table"><caption class="bd-sr-only">Charges</caption>'
                    || '<thead><tr><th scope="col">Charge</th><th scope="col" class="bd-table__num">Amount</th></tr></thead><tbody>';
                l_n := 0;
                for c in (select ty, amt from json_table(l_l1, '$.charges[*]'
                              columns (ty varchar2(100) path '$.type', amt number path '$.amount'))) loop
                    l_n := l_n + 1;
                    l := l || '<tr><td>' || e(type_label(c.ty)) || '</td><td class="bd-table__num bd-num">' || e(pkr(c.amt)) || '</td></tr>';
                end loop;
                if l_n = 0 then
                    l := l || '<tr><td colspan="2" class="bd-muted">No charge lines were read from this bill.</td></tr>';
                end if;
                l := l || '</tbody><tfoot><tr><th scope="row">Total charges</th><td class="bd-table__num bd-num">' || e(pkr(s.tc))
                    || '</td></tr></tfoot></table></div>';

                -- taxes
                l := l || '<h3 class="bd-h3">Taxes ' || chip('taxes_sum') || '</h3>'
                    || '<div class="bd-tablewrap"><table class="bd-table"><caption class="bd-sr-only">Taxes</caption>'
                    || '<thead><tr><th scope="col">Tax</th><th scope="col" class="bd-table__num">Amount</th></tr></thead><tbody>';
                l_n := 0;
                for c in (select ty, amt from json_table(l_l1, '$.taxes[*]'
                              columns (ty varchar2(100) path '$.type', amt number path '$.amount'))) loop
                    l_n := l_n + 1;
                    l := l || '<tr><td>' || e(type_label(c.ty)) || '</td><td class="bd-table__num bd-num">' || e(pkr(c.amt)) || '</td></tr>';
                end loop;
                if l_n = 0 then
                    l := l || '<tr><td colspan="2" class="bd-muted">No separate tax lines are printed on this bill.</td></tr>';
                end if;
                l := l || '</tbody><tfoot><tr><th scope="row">Total taxes</th><td class="bd-table__num bd-num">' || e(pkr(s.tt))
                    || '</td></tr></tfoot></table></div>';
            end loop;

            -- validation
            l := l || '<h3 class="bd-h3">Validation checks</h3>';
            l_n := 0;
            for c in (select id, status, message from json_table(l_flags, '$.checks[*]'
                          columns (id varchar2(100) path '$.id', status varchar2(20) path '$.status',
                                   message varchar2(1000) path '$.message'))) loop
                if l_n = 0 then
                    l := l || '<ul class="bd-checks">';
                end if;
                l_n := l_n + 1;
                l := l || '<li class="bd-checks__item">'
                    || case when c.status = 'pass'
                            then '<span class="bd-badge bd-badge--ok"><span class="fa fa-check" aria-hidden="true"></span> Pass</span>'
                            when c.status = 'fail'
                            then '<span class="bd-badge bd-badge--danger"><span class="fa fa-times" aria-hidden="true"></span> Fail</span>'
                            else '<span class="bd-badge bd-badge--warn"><span class="fa fa-exclamation-triangle" aria-hidden="true"></span> ' || e(initcap(c.status)) || '</span>'
                       end
                    || ' <span>' || txt(c.message) || '</span></li>';
            end loop;
            l := l || case when l_n = 0 then '<p class="bd-muted">No validation results are stored for this bill.</p>' else '</ul>' end;

            -- level 1 json
            select json_serialize(l_l1 returning varchar2(32000) pretty) into l_pretty from dual;
            l := l || '<details class="bd-details"><summary>Level 1 JSON</summary>'
                || '<button type="button" class="bd-btn bd-btn--ghost" data-bd-copy="#bd-l1-json"><span class="fa fa-copy" aria-hidden="true"></span> Copy</button>'
                || '<pre class="bd-pre" id="bd-l1-json" tabindex="0">'
                || e(l_pretty) || '</pre></details>';
        end if;

        l := l || '</div></div>';   -- data, detail

        -- level 2 answers
        l := l || '<section class="bd-answers" aria-labelledby="bd-answers-title"><h2 class="bd-h2" id="bd-answers-title">The 12 answers</h2>';
        l_n := 0;
        for a in (select question_id, question, answer, method_note, is_estimate
                    from bd_answer
                   where bill_id = l_id and question_id is not null
                   order by to_number(regexp_substr(question_id, '\d+')), answer_id) loop
            if l_n = 0 then
                l := l || '<ol class="bd-qa">';
            end if;
            l_n := l_n + 1;
            l := l || '<li class="bd-qa__item"><div class="bd-qa__q"><span class="bd-badge">' || e(a.question_id) || '</span> '
                || txt(a.question) || '</div><div class="bd-qa__a">' || e(dbms_lob.substr(a.answer, 8000, 1))
                || case when a.is_estimate = 'Y' then ' <span class="bd-badge bd-badge--estimate">Estimate</span>' end
                || '</div>'
                || case when a.method_note is not null
                        then '<details class="bd-details"><summary>How we calculated this</summary><p>' || e(a.method_note) || '</p></details>' end
                || '</li>';
        end loop;
        if l_n = 0 then
            l := l || '<p class="bd-muted">'
                || case when l_stat = 'ERROR' then 'No answers, because the bill could not be processed.'
                        when l_stat = 'ANSWERED' then 'No answers are stored for this bill.'
                        else 'Answers appear here once the bill has been read and checked.' end || '</p>';
        else
            l := l || '</ol>';
        end if;
        return l || '</section>';
    end bill_detail_html;

    function ask_html(p_bill_id in number) return clob is
        l      clob;
        l_id   number := p_bill_id;
        l_code bd_bill.bill_code%type;
        l_n    pls_integer := 0;
    begin
        if l_id is null then
            select max(bill_id) into l_id from bd_bill where status = 'ANSWERED' and bill_code not like 'FX!_%' escape '!' and bill_code not like 'TRAIN!_%' escape '!';
        end if;
        if l_id is null then
            return '<div class="bd-placeholder"><span class="bd-placeholder__icon fa fa-comments-o" aria-hidden="true"></span>'
                || '<div><h2 class="bd-placeholder__title">No processed bill yet</h2><p class="bd-muted">Upload a bill on the '
                || '<a href="' || e(apex_page.get_url(p_page => 1)) || '">Upload page</a> first, then ask questions about it here.</p></div></div>';
        end if;
        select bill_code into l_code from bd_bill where bill_id = l_id;

        l := '<div class="bd-chat" data-bd-widget="ask" data-bd-bill="' || l_id || '">'
          || '<div class="bd-row"><label class="bd-label" for="bd-ask-bill">Bill</label><select id="bd-ask-bill" class="bd-select" data-bd-bill-select>';
        for b in (select * from (select bill_id, bill_code from bd_bill where status = 'ANSWERED' and bill_code not like 'FX!_%' escape '!' and bill_code not like 'TRAIN!_%' escape '!' order by bill_id desc) where rownum <= 50) loop
            l := l || '<option value="' || b.bill_id || '" data-url="' || e(ask_url(b.bill_id)) || '"'
                || case when b.bill_id = l_id then ' selected' end || '>' || e(b.bill_code) || ' (#' || b.bill_id || ')</option>';
        end loop;
        l := l || '</select><a class="bd-btn bd-btn--ghost" href="' || e(bill_url(l_id)) || '">View bill</a></div>';

        -- suggestion chips (the 12 canonical questions of this bill)
        l := l || '<div class="bd-chips" role="group" aria-label="Suggested questions">';
        for q in (select distinct question_id, question from bd_answer
                   where bill_id = l_id and question_id is not null
                   order by to_number(regexp_substr(question_id, '\d+'))) loop
            l := l || '<button type="button" class="bd-chip" data-bd-chip="' || e(q.question) || '">' || e(q.question_id) || '</button>';
        end loop;
        l := l || '</div>';

        l := l || '<div class="bd-chat__log" role="log" aria-live="polite" aria-label="Conversation about ' || e(l_code) || '">';
        for h in (select question, answer, is_estimate, method_note
                    from bd_answer where bill_id = l_id and question_id is null order by answer_id) loop
            l_n := l_n + 1;
            l := l || '<div class="bd-msg bd-msg--q">' || e(h.question) || '</div><div class="bd-msg bd-msg--a">'
                || e(dbms_lob.substr(h.answer, 8000, 1))
                || case when h.is_estimate = 'Y' then ' <span class="bd-badge bd-badge--estimate">Estimate</span>' end
                || case when h.method_note is not null
                        then '<details class="bd-details"><summary>How we calculated this</summary><p>' || e(h.method_note) || '</p></details>' end
                || '</div>';
        end loop;
        if l_n = 0 then
            l := l || '<p class="bd-muted" data-bd-empty>No questions asked about this bill yet. Pick a suggestion above or type your own.</p>';
        end if;
        l := l || '</div>'
          || '<div class="bd-chat__form" role="group" aria-label="Ask a question" data-bd-ask-form><label class="bd-sr-only" for="bd-ask-input">Your question</label>'
          || '<input type="text" id="bd-ask-input" class="bd-input" maxlength="500" autocomplete="off" placeholder="Ask a question about this bill, for example: how much tax did I pay?" required>'
          || '<button type="button" class="bd-btn bd-btn--primary" data-bd-ask-send><span class="fa fa-paper-plane" aria-hidden="true"></span> Ask</button></div></div>';
        return l;
    end ask_html;

    function admin_html return clob is
        l      clob;
        l_prov varchar2(40);
        l_n    pls_integer := 0;
        l_fail pls_integer;
    begin
        l_prov := bd_llm.current_provider;
        select count(*) into l_fail from bd_bill where status = 'ERROR';
        l := '<div data-bd-widget="admin"><div class="bd-row"><span>Active provider: <strong>' || e(l_prov) || '</strong></span>'
          || '<button type="button" class="bd-btn bd-btn--ghost" data-bd-provider="gemini"' || case when l_prov = 'gemini' then ' disabled' end || '>Use Gemini</button>'
          || '<button type="button" class="bd-btn bd-btn--ghost" data-bd-provider="anthropic"' || case when l_prov = 'anthropic' then ' disabled' end || '>Use Anthropic</button>'
          || '<button type="button" class="bd-btn bd-btn--primary" data-bd-ping>Test connection</button></div>'
          || '<p class="bd-admin__out" role="status" aria-live="polite" data-bd-ping-out></p>'
          || '<h3 class="bd-h3">Storage</h3><div class="bd-row"><span>Failed uploads: <strong data-bd-failed-count>' || l_fail || '</strong></span>'
          || '<button type="button" class="bd-btn bd-btn--ghost" data-bd-delete-failed' || case when l_fail = 0 then ' disabled' end
          || '>Delete failed uploads</button></div>'
          || '<p class="bd-admin__out" role="status" aria-live="polite" data-bd-delete-out></p>'
          || '<h3 class="bd-h3">Configuration</h3><div class="bd-tablewrap"><table class="bd-table"><caption class="bd-sr-only">Configuration</caption>'
          || '<thead><tr><th scope="col">Key</th><th scope="col">Value</th></tr></thead><tbody>';
        for c in (select config_key, config_value, is_secret from bd_config
                   where config_key in ('MODEL_PROVIDER', 'EXTRACT_MODEL', 'VERIFY_MODEL', 'CHAT_MODEL', 'WEB_CREDENTIAL',
                                        'GEMINI_WEB_CREDENTIAL', 'MAX_TOKENS_EXTRACT', 'HTTP_TIMEOUT_S',
                                        'APP_ID', 'HTTP_WALLET_PATH')
                      or config_key like 'ANTHROPIC\_%\_MODEL' escape '\' or config_key like 'GEMINI\_%\_MODEL' escape '\'
                   order by config_key) loop
            l := l || '<tr><th scope="row">' || e(c.config_key) || '</th><td class="bd-num">'
                || case when c.is_secret = 'Y' then '(hidden)' else txt(substr(c.config_value, 1, 200)) end || '</td></tr>';
        end loop;
        l := l || '</tbody></table></div><h3 class="bd-h3">Recent model calls</h3><div class="bd-tablewrap"><table class="bd-table">'
          || '<caption class="bd-sr-only">Recent model calls</caption><thead><tr><th scope="col">When</th><th scope="col">Purpose</th>'
          || '<th scope="col">Model</th><th scope="col">Bill</th><th scope="col" class="bd-table__num">Tokens in/out</th>'
          || '<th scope="col" class="bd-table__num">Latency</th><th scope="col">Result</th></tr></thead><tbody>';
        for g in (select * from (select log_id, created_on, purpose, model, bill_id, input_tokens, output_tokens,
                                        latency_ms, http_status, error_code, stop_reason
                                   from bd_llm_log order by log_id desc) where rownum <= 25) loop
            l_n := l_n + 1;
            l := l || '<tr><td>' || to_char(g.created_on, 'DD Mon HH24:MI:SS') || '</td><td>' || txt(g.purpose) || '</td><td>' || txt(g.model)
                || '</td><td>' || e(nvl(to_char(g.bill_id), dash)) || '</td><td class="bd-table__num bd-num">'
                || e(nvl(to_char(g.input_tokens), dash) || ' / ' || nvl(to_char(g.output_tokens), dash))
                || '</td><td class="bd-table__num bd-num">' || case when g.latency_ms is null then dash else e(to_char(round(g.latency_ms / 1000, 1), 'FM999990D0', 'NLS_NUMERIC_CHARACTERS=''.,''') || ' s') end
                || '</td><td>' || case when g.error_code is not null
                                       then '<span class="bd-badge bd-badge--danger">' || e(g.error_code) || '</span>'
                                       else '<span class="bd-badge bd-badge--ok">' || e(nvl(to_char(g.http_status), 'OK')) || '</span>' end
                || '</td></tr>';
        end loop;
        if l_n = 0 then
            l := l || '<tr><td colspan="7" class="bd-muted">No model calls logged yet.</td></tr>';
        end if;
        return l || '</tbody></table></div></div>';
    end admin_html;

end bd_ui;
/
