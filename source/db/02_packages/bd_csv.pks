create or replace package bd_csv
authid definer
as
    ----------------------------------------------------------------------------
    -- BD_CSV  --  RFC-4180 CSV reader and writer (no tables, no LLM).
    --
    -- Reader (parse):
    --   * fields separated by ',', records by CRLF, LF or a lone CR
    --   * a field starting with '"' is quoted: '""' inside it is one '"', and
    --     commas / line breaks inside it are data
    --   * a leading UTF-8 BOM (U+FEFF) is skipped
    --   * a final line break does not create an extra record; a completely
    --     empty line (no characters at all) is skipped
    --   * malformed input raises BD-00610 (unterminated quote, or text after
    --     a closing quote)
    -- Writer (quote / append_row / to_csv):
    --   * a field is quoted only when it contains '"', ',', CR or LF
    --     (minimal quoting, the way the challenge templates are written),
    --     every '"' inside is doubled
    --   * records end with the given line ending (detect_eol of the template)
    -- Error codes: BD-00610 malformed CSV, BD-00611 field longer than 32767
    ----------------------------------------------------------------------------

    c_crlf constant varchar2(2) := chr(13) || chr(10);
    c_lf   constant varchar2(1) := chr(10);

    type t_fields is table of varchar2(32767) index by pls_integer;   -- dense 1..n
    type t_rows   is table of t_fields       index by pls_integer;    -- dense 1..n

    -- all records of p_csv (header included, as record 1)
    function parse(p_csv in clob) return t_rows;

    -- the line ending of the first record: c_crlf or c_lf (c_crlf when the
    -- text has no line break); a lone CR counts as CRLF
    function detect_eol(p_csv in clob) return varchar2;

    -- 'CRLF' | 'LF' for a line ending value
    function eol_name(p_eol in varchar2) return varchar2;
    -- line ending value for 'CRLF' | 'LF' (anything else: CRLF)
    function eol_value(p_name in varchar2) return varchar2;

    -- one field, quoted if needed
    function quote(p_value in varchar2) return varchar2;

    -- appends one record (fields + p_eol) to p_csv (created when null)
    procedure append_row(
        p_csv    in out nocopy clob,
        p_fields in t_fields,
        p_eol    in varchar2 default c_crlf
    );

    -- appends a pre-built line (e.g. a header copied from a template) + p_eol
    procedure append_line(
        p_csv  in out nocopy clob,
        p_line in varchar2,
        p_eol  in varchar2 default c_crlf
    );

    -- the whole document
    function to_csv(p_rows in t_rows, p_eol in varchar2 default c_crlf) return clob;

    -- convenience constructor (fields after the last non-null-default are left out)
    function fields(
        p1 in varchar2,
        p2 in varchar2 default null,
        p3 in varchar2 default null,
        p4 in varchar2 default null,
        p_count in pls_integer default null    -- number of fields; null = 4 if p4, 3 if p3 ...
    ) return t_fields;

    -- SQL-friendly helpers
    function row_count(p_csv in clob) return pls_integer;            -- records incl. header
    function field_at(p_csv in clob, p_row in pls_integer, p_col in pls_integer) return varchar2;

end bd_csv;
/
