create or replace package body bd_csv
as
    c_chunk constant pls_integer := 8000;

    ----------------------------------------------------------------------------
    -- chunked character reader over a CLOB
    ----------------------------------------------------------------------------
    type t_reader is record (
        len     number,
        buf     varchar2(32767),
        buf_pos number          -- 1-based offset of buf(1) in the CLOB
    );

    function char_at(p_csv in clob, r in out nocopy t_reader, p_pos in number) return varchar2
    is
    begin
        if p_pos > r.len or p_pos < 1 then
            return null;
        end if;
        if r.buf_pos is null or p_pos < r.buf_pos or p_pos >= r.buf_pos + nvl(length(r.buf), 0) then
            r.buf     := dbms_lob.substr(p_csv, c_chunk, p_pos);
            r.buf_pos := p_pos;
        end if;
        return substr(r.buf, p_pos - r.buf_pos + 1, 1);
    end char_at;

    ----------------------------------------------------------------------------
    function parse(p_csv in clob) return t_rows
    is
        l_rows      t_rows;
        l_fields    t_fields;
        l_field     varchar2(32767);
        l_r         t_reader;
        l_pos       number := 1;
        l_c         varchar2(4 char);
        l_in_q      boolean := false;
        l_after_q   boolean := false;    -- just closed a quoted field
        l_quoted    boolean := false;    -- current field was quoted
        l_line_chars pls_integer := 0;   -- characters seen in the current record

        procedure add_char(p_c in varchar2) is
        begin
            if nvl(lengthb(l_field), 0) + lengthb(p_c) > 32767 then
                bd_core.raise_bd('BD-00611', 'CSV field longer than 32767 bytes in record ' || (l_rows.count + 1) || '.');
            end if;
            l_field := l_field || p_c;
        end add_char;

        procedure end_field is
        begin
            l_fields(l_fields.count + 1) := l_field;
            l_field   := null;
            l_after_q := false;
            l_quoted  := false;
        end end_field;

        procedure end_record is
        begin
            end_field;
            -- a completely empty line is skipped
            if not (l_fields.count = 1 and l_fields(1) is null and l_line_chars = 0) then
                l_rows(l_rows.count + 1) := l_fields;
            end if;
            l_fields.delete;
            l_line_chars := 0;
        end end_record;
    begin
        if p_csv is null then
            return l_rows;
        end if;
        l_r.len := dbms_lob.getlength(p_csv);
        if l_r.len = 0 then
            return l_rows;
        end if;
        if char_at(p_csv, l_r, 1) = unistr('\FEFF') then
            l_pos := 2;
        end if;

        while l_pos <= l_r.len loop
            l_c := char_at(p_csv, l_r, l_pos);
            if l_in_q then
                if l_c = '"' then
                    if char_at(p_csv, l_r, l_pos + 1) = '"' then
                        add_char('"');
                        l_pos := l_pos + 1;
                    else
                        l_in_q    := false;
                        l_after_q := true;
                    end if;
                else
                    add_char(l_c);
                end if;
                l_line_chars := l_line_chars + 1;
            else
                if l_c = ',' then
                    end_field;
                    l_line_chars := l_line_chars + 1;
                elsif l_c = chr(13) or l_c = chr(10) then
                    if l_c = chr(13) and char_at(p_csv, l_r, l_pos + 1) = chr(10) then
                        l_pos := l_pos + 1;
                    end if;
                    end_record;
                elsif l_after_q then
                    bd_core.raise_bd('BD-00610', 'Malformed CSV: text after a closing quote in record '
                        || (l_rows.count + 1) || ', field ' || (l_fields.count + 1) || '.');
                elsif l_c = '"' and l_field is null and not l_quoted then
                    l_in_q   := true;
                    l_quoted := true;
                    l_line_chars := l_line_chars + 1;
                else
                    add_char(l_c);
                    l_line_chars := l_line_chars + 1;
                end if;
            end if;
            l_pos := l_pos + 1;
        end loop;

        if l_in_q then
            bd_core.raise_bd('BD-00610', 'Malformed CSV: unterminated quoted field in record ' || (l_rows.count + 1) || '.');
        end if;
        if l_line_chars > 0 or l_fields.count > 0 then
            end_record;
        end if;
        return l_rows;
    end parse;

    ----------------------------------------------------------------------------
    function detect_eol(p_csv in clob) return varchar2
    is
        l_r   t_reader;
        l_pos number := 1;
        l_c   varchar2(4 char);
        l_in_q boolean := false;
    begin
        if p_csv is null then
            return c_crlf;
        end if;
        l_r.len := dbms_lob.getlength(p_csv);
        while l_pos <= l_r.len loop
            l_c := char_at(p_csv, l_r, l_pos);
            if l_c = '"' then
                l_in_q := not l_in_q;          -- '""' toggles twice: harmless
            elsif not l_in_q and l_c = chr(10) then
                return c_lf;
            elsif not l_in_q and l_c = chr(13) then
                return c_crlf;
            end if;
            l_pos := l_pos + 1;
        end loop;
        return c_crlf;
    end detect_eol;

    function eol_name(p_eol in varchar2) return varchar2
    is
    begin
        return case when p_eol = c_lf then 'LF' else 'CRLF' end;
    end eol_name;

    function eol_value(p_name in varchar2) return varchar2
    is
    begin
        return case when upper(p_name) = 'LF' then c_lf else c_crlf end;
    end eol_value;

    ----------------------------------------------------------------------------
    function quote(p_value in varchar2) return varchar2
    is
    begin
        if p_value is null then
            return null;
        end if;
        if instr(p_value, '"') > 0 or instr(p_value, ',') > 0
           or instr(p_value, chr(13)) > 0 or instr(p_value, chr(10)) > 0 then
            return '"' || replace(p_value, '"', '""') || '"';
        end if;
        return p_value;
    end quote;

    procedure write(p_csv in out nocopy clob, p_text in varchar2)
    is
    begin
        if p_text is not null then
            dbms_lob.writeappend(p_csv, length(p_text), p_text);
        end if;
    end write;

    procedure ensure(p_csv in out nocopy clob)
    is
    begin
        if p_csv is null then
            dbms_lob.createtemporary(p_csv, true);
        end if;
    end ensure;

    procedure append_row(
        p_csv    in out nocopy clob,
        p_fields in t_fields,
        p_eol    in varchar2 default c_crlf
    )
    is
    begin
        ensure(p_csv);
        for i in 1 .. p_fields.count loop
            if i > 1 then
                write(p_csv, ',');
            end if;
            -- quote() may double the length: write long fields in pieces
            if p_fields(i) is not null and length(p_fields(i)) > 16000 then
                write(p_csv, '"');
                write(p_csv, replace(substr(p_fields(i), 1, 8000), '"', '""'));
                write(p_csv, replace(substr(p_fields(i), 8001, 8000), '"', '""'));
                write(p_csv, replace(substr(p_fields(i), 16001, 8000), '"', '""'));
                write(p_csv, replace(substr(p_fields(i), 24001), '"', '""'));
                write(p_csv, '"');
            else
                write(p_csv, quote(p_fields(i)));
            end if;
        end loop;
        write(p_csv, nvl(p_eol, c_crlf));
    end append_row;

    procedure append_line(
        p_csv  in out nocopy clob,
        p_line in varchar2,
        p_eol  in varchar2 default c_crlf
    )
    is
    begin
        ensure(p_csv);
        write(p_csv, p_line);
        write(p_csv, nvl(p_eol, c_crlf));
    end append_line;

    function to_csv(p_rows in t_rows, p_eol in varchar2 default c_crlf) return clob
    is
        l_csv clob;
    begin
        ensure(l_csv);
        for i in 1 .. p_rows.count loop
            append_row(l_csv, p_rows(i), p_eol);
        end loop;
        return l_csv;
    end to_csv;

    function fields(
        p1 in varchar2,
        p2 in varchar2 default null,
        p3 in varchar2 default null,
        p4 in varchar2 default null,
        p_count in pls_integer default null
    ) return t_fields
    is
        l_f t_fields;
        l_n pls_integer := coalesce(p_count,
                                    case when p4 is not null then 4
                                         when p3 is not null then 3
                                         when p2 is not null then 2
                                         else 1 end);
    begin
        if l_n >= 1 then l_f(1) := p1; end if;
        if l_n >= 2 then l_f(2) := p2; end if;
        if l_n >= 3 then l_f(3) := p3; end if;
        if l_n >= 4 then l_f(4) := p4; end if;
        return l_f;
    end fields;

    function row_count(p_csv in clob) return pls_integer
    is
    begin
        return parse(p_csv).count;
    end row_count;

    function field_at(p_csv in clob, p_row in pls_integer, p_col in pls_integer) return varchar2
    is
        l_rows t_rows := parse(p_csv);
    begin
        if l_rows.exists(p_row) and l_rows(p_row).exists(p_col) then
            return l_rows(p_row)(p_col);
        end if;
        return null;
    end field_at;

end bd_csv;
/
