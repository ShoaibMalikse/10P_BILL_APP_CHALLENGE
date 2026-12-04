create or replace package body bd_parse
as
    c_nls_num   constant varchar2(40) := 'NLS_NUMERIC_CHARACTERS=''.,''';
    c_num_mask  constant varchar2(40) := '99999999999999999999D9999999999';

    type t_tokens is table of varchar2(100) index by pls_integer;

    ----------------------------------------------------------------------------
    -- helpers
    ----------------------------------------------------------------------------
    function is_digits(p_text in varchar2, p_min in pls_integer, p_max in pls_integer)
        return boolean
    is
    begin
        return p_text is not null
           and regexp_like(p_text, '^[0-9]+$')
           and length(p_text) between p_min and p_max;
    end is_digits;

    -- '26' -> 2026, '2026' -> 2026; anything else null
    function to_year(p_text in varchar2) return pls_integer
    is
    begin
        if is_digits(p_text, 4, 4) then
            return to_number(p_text);
        elsif is_digits(p_text, 2, 2) then
            return 2000 + to_number(p_text);
        end if;
        return null;
    end to_year;

    -- month from a word or a 1-2 digit number
    function to_month(p_text in varchar2) return pls_integer
    is
        l_m pls_integer;
    begin
        if is_digits(p_text, 1, 2) then
            l_m := to_number(p_text);
            return case when l_m between 1 and 12 then l_m end;
        end if;
        return month_no(p_text);
    end to_month;

    function make_date(p_y in pls_integer, p_m in pls_integer, p_d in pls_integer) return date
    is
    begin
        if p_y is null or p_m is null or p_d is null
           or p_y not between 1900 and 2199 or p_m not between 1 and 12 or p_d not between 1 and 31 then
            return null;
        end if;
        -- invalid calendar dates (31-Feb) -> null
        return to_date(to_char(p_y, 'FM0000') || '-' || to_char(p_m, 'FM00') || '-' || to_char(p_d, 'FM00')
                       default null on conversion error, 'FXYYYY-MM-DD');
    end make_date;

    -- Upper-case, drop ordinal suffixes, split letters from digits, and break
    -- on every non-alphanumeric character. '22nd Sep-2026' -> 22 | SEP | 2026
    function tokenize(p_text in varchar2, p_tokens out t_tokens) return pls_integer
    is
        l_s   varchar2(4000) := upper(trim(p_text));
        l_cnt pls_integer;
    begin
        p_tokens.delete;
        if l_s is null then
            return 0;
        end if;
        l_s := regexp_replace(l_s, '([0-9])(ST|ND|RD|TH)([^A-Z]|$)', '\1\3');
        l_s := regexp_replace(l_s, '([A-Z])([0-9])', '\1 \2');
        l_s := regexp_replace(l_s, '([0-9])([A-Z])', '\1 \2');
        l_s := trim(regexp_replace(l_s, '[^A-Z0-9]+', ' '));
        if l_s is null then
            return 0;
        end if;
        l_cnt := regexp_count(l_s, ' ') + 1;
        for i in 1 .. l_cnt loop
            p_tokens(i) := regexp_substr(l_s, '[^ ]+', 1, i);
        end loop;
        return l_cnt;
    end tokenize;

    ----------------------------------------------------------------------------
    function month_no(p_word in varchar2) return pls_integer deterministic
    is
        type t_names is varray(12) of varchar2(9);
        l_names t_names := t_names('JANUARY','FEBRUARY','MARCH','APRIL','MAY','JUNE',
                                   'JULY','AUGUST','SEPTEMBER','OCTOBER','NOVEMBER','DECEMBER');
        l_w varchar2(100) := upper(trim(p_word));
    begin
        if l_w is null or length(l_w) < 3 or not regexp_like(l_w, '^[A-Z]+$') then
            return null;
        end if;
        for i in 1 .. 12 loop
            if l_names(i) like l_w || '%' then
                return i;
            end if;
        end loop;
        return null;
    end month_no;

    ----------------------------------------------------------------------------
    function to_amount(p_text in varchar2) return number deterministic
    is
        l_s   varchar2(4000);
        l_neg boolean := false;
        l_num number;
    begin
        if p_text is null then
            return null;
        end if;
        l_s := upper(p_text);
        -- unicode minus / en dash / em dash -> '-'
        l_s := translate(l_s, unistr('\2212\2013\2014'), '---');
        l_s := regexp_replace(l_s, '[[:space:]]+', '');
        -- currency markers
        l_s := regexp_replace(l_s, '(PKR|RS\.?|RUPEES)', '');
        -- trailing "/-" (e.g. 19,964/-)
        l_s := regexp_replace(l_s, '/-$', '');
        -- DR (debit) suffix carries no sign
        if regexp_like(l_s, 'DR\.?$') then
            l_s := regexp_replace(l_s, 'DR\.?$', '');
        end if;
        -- CR (credit) suffix -> negative
        if regexp_like(l_s, 'CR\.?$') then
            l_neg := true;
            l_s := regexp_replace(l_s, 'CR\.?$', '');
        end if;
        -- (123.45) -> negative
        if regexp_like(l_s, '^\(.*\)$') then
            l_neg := true;
            l_s := substr(l_s, 2, length(l_s) - 2);
        end if;
        -- leading / trailing minus -> negative; leading plus is ignored
        if regexp_like(l_s, '^-+') then
            l_neg := true;
            l_s := regexp_replace(l_s, '^-+', '');
        elsif regexp_like(l_s, '^\+') then
            l_s := substr(l_s, 2);
        end if;
        if regexp_like(l_s, '-+$') then
            l_neg := true;
            l_s := regexp_replace(l_s, '-+$', '');
        end if;
        l_s := replace(l_s, ',', '');

        if l_s is null or not regexp_like(l_s, '^([0-9]+(\.[0-9]*)?|\.[0-9]+)$') then
            return null;
        end if;
        l_s := rtrim(l_s, '.');
        l_num := to_number(l_s default null on conversion error, c_num_mask, c_nls_num);
        if l_num is null then
            return null;
        end if;
        return case when l_neg then -l_num else l_num end;
    exception
        when others then
            return null;
    end to_amount;

    ----------------------------------------------------------------------------
    function to_negative(p_text in varchar2) return number deterministic
    is
    begin
        return -abs(to_amount(p_text));
    end to_negative;

    ----------------------------------------------------------------------------
    function to_date_any(p_text in varchar2) return date deterministic
    is
        t     t_tokens;
        l_cnt pls_integer;
    begin
        l_cnt := tokenize(p_text, t);
        if l_cnt <> 3 then
            return null;
        end if;

        if is_digits(t(1), 4, 4) then
            -- 2026-09-22 / 2026 SEP 22
            return make_date(to_number(t(1)), to_month(t(2)),
                             case when is_digits(t(3), 1, 2) then to_number(t(3)) end);
        elsif is_digits(t(1), 1, 2) then
            -- day first: 22 SEP 2026 / 24 AUG 26 / 22/09/2026 / 22.09.26
            return make_date(to_year(t(3)), to_month(t(2)), to_number(t(1)));
        elsif month_no(t(1)) is not null and is_digits(t(2), 1, 2) then
            -- SEP 22 2026
            return make_date(to_year(t(3)), month_no(t(1)), to_number(t(2)));
        end if;
        return null;
    exception
        when others then
            return null;
    end to_date_any;

    ----------------------------------------------------------------------------
    function to_period(p_text in varchar2) return date deterministic
    is
        t     t_tokens;
        l_cnt pls_integer;
        l_d   date;
    begin
        l_cnt := tokenize(p_text, t);
        if l_cnt = 2 then
            if month_no(t(1)) is not null then
                -- SEP 26 / SEP25 / MAR 2026 / July 2026
                return make_date(to_year(t(2)), month_no(t(1)), 1);
            elsif is_digits(t(1), 4, 4) then
                -- 2026-03 / 2026 MAR
                return make_date(to_number(t(1)), to_month(t(2)), 1);
            elsif is_digits(t(1), 1, 2) and (is_digits(t(2), 2, 2) or is_digits(t(2), 4, 4)) then
                -- 03/2026 / 09/26 (MM/YY)
                return make_date(to_year(t(2)), to_month(t(1)), 1);
            end if;
            return null;
        elsif l_cnt = 3 then
            l_d := to_date_any(p_text);
            return trunc(l_d, 'MM');
        end if;
        return null;
    exception
        when others then
            return null;
    end to_period;

    ----------------------------------------------------------------------------
    function period_to_text(p_date in date) return varchar2 deterministic
    is
    begin
        return to_char(p_date, 'YYYY-MM');
    end period_to_text;

    ----------------------------------------------------------------------------
    function date_to_text(p_date in date) return varchar2 deterministic
    is
    begin
        return to_char(p_date, 'YYYY-MM-DD');
    end date_to_text;

    ----------------------------------------------------------------------------
    function month_name(p_date in date) return varchar2 deterministic
    is
    begin
        return to_char(p_date, 'FMMonth YYYY', 'NLS_DATE_LANGUAGE=ENGLISH');
    end month_name;

    ----------------------------------------------------------------------------
    function fmt_num(p_value in number, p_decimals in pls_integer default null)
        return varchar2 deterministic
    is
        l_dec pls_integer;
    begin
        if p_value is null then
            return null;
        end if;
        l_dec := coalesce(p_decimals, case when p_value = trunc(p_value) then 0 else 2 end);
        l_dec := greatest(0, least(l_dec, 10));
        return to_char(round(p_value, l_dec),
                       'FM999G999G999G999G999G990' || case when l_dec > 0 then 'D' || rpad('0', l_dec, '0') end,
                       c_nls_num);
    end fmt_num;

    ----------------------------------------------------------------------------
    function fmt_pkr(p_amount in number, p_decimals in pls_integer default null)
        return varchar2 deterministic
    is
    begin
        if p_amount is null then
            return null;
        end if;
        return 'PKR ' || fmt_num(p_amount, p_decimals);
    end fmt_pkr;

end bd_parse;
/
