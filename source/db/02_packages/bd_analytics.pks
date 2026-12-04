create or replace package bd_analytics
authid definer
as
    ----------------------------------------------------------------------------
    -- BD_ANALYTICS  --  deterministic Level 2 history maths for ONE bill.
    --
    -- Pure reads of BD_BILL (l1_json) and BD_HISTORY; no DML, no LLM.
    -- All month lists are ordered oldest -> newest.
    --
    -- Windows (design decision 8):
    --   PREV  = the printed usage-history months BEFORE the bill month
    --           (at most the latest 12; KE: 12 earlier bars of the 13-month
    --           chart; IESCO/LESCO: the 12-month table, which already excludes
    --           the bill month)
    --   INCL  = PREV + the bill month itself (the KE current bar, or a row
    --           built from l1 units_consumed / current_bill when the history
    --           does not print it). If the current units are unknown, INCL = PREV.
    -- Usage history source: 'bar-chart' rows if any, else 'table' rows.
    -- Payment rows (Q8): 'payment-panel' rows if any (KE, 3 months), else the
    -- usage rows that carry a bill amount.
    ----------------------------------------------------------------------------

    c_pay_tolerance constant number := 1;     -- PKR; payment >= bill - 1 counts as paid (rounding)
    c_ratio_min     constant number := 0.5;   -- seasonal ratio outside [min,max] -> fallback
    c_ratio_max     constant number := 2;

    type t_month is record (
        period          date,
        label           varchar2(100),
        units           number,
        bill_amount     number,
        payment_amount  number,
        pay_date        date,
        is_current      varchar2(1),          -- Y = the bill month itself
        pay_status      varchar2(20)          -- classify_payments only:
                                              -- PAID | OVERPAID | PARTIAL | UNPAID | LATEST_UNPAID | CREDIT | NO_BILL
    );
    type t_months is table of t_month;

    type t_stats is record (
        month_cnt     pls_integer,            -- months in the list
        units_cnt     pls_integer,            -- months with units printed
        sum_units     number,
        avg_units     number,                 -- unrounded
        max_units     number,
        max_periods   varchar2(400),          -- 'YYYY-MM,YYYY-MM' (ties)
        min_units     number,
        min_periods   varchar2(400),
        negative_cnt  pls_integer,
        first_period  date,
        last_period   date
    );

    type t_forecast is record (
        method          varchar2(20),         -- SEASONAL_RATIO | THREE_MONTH_AVG | NONE
        target_period   date,                 -- bill month + 1
        forecast_units  number,               -- rounded to whole units
        raw_value       number,
        base_period     date,                 -- target - 12 months
        base_units      number,
        ratio_periods   varchar2(400),        -- this-year months paired with last year
        ratio_num       number,               -- sum of paired this-year units
        ratio_den       number,               -- sum of the same months last year
        ratio           number,
        avg3            number,               -- 3-month average (always computed when possible)
        avg3_periods    varchar2(400),
        avg3_units      varchar2(400),
        fallback_reason varchar2(400)         -- why the seasonal method was not used
    );

    -- the bill month (1st of month) from l1_json.bill_month; if missing, the
    -- month after the last usage-history period
    function bill_period(p_bill_id in number) return date;

    -- printed units for the bill month: l1 units_consumed, else the current
    -- history row's units; null if neither is printed
    function current_units(p_bill_id in number) return number;

    -- 'bar-chart' | 'table' | null (no usage history)
    function usage_source(p_bill_id in number) return varchar2;

    -- the window (see header). p_include_current = 'Y' gives INCL.
    function history_window(p_bill_id in number, p_include_current in varchar2 default 'N') return t_months;

    -- simple statistics over the units of a list
    function stats(p_months in t_months) return t_stats;

    -- row for a period (period null when absent)
    function find_month(p_months in t_months, p_period in date) return t_month;

    -- the same calendar month one year before the bill month, searched in the
    -- whole printed usage history (period null when not printed)
    function same_month_last_year(p_bill_id in number) return t_month;

    -- months of p_months in a season: 'SUMMER' = Jun-Aug, 'WINTER' = Dec-Feb
    function season(p_months in t_months, p_season in varchar2) return t_months;

    -- last p_n months of the list that have units
    function last_n(p_months in t_months, p_n in pls_integer) return t_months;

    -- next-month forecast (brief 3.3 Q10):
    --   seasonal ratio = units(target-12) * sum(recent paired months) / sum(same months last year)
    --   using the last 3 months of INCL that have a printed year-earlier month;
    --   falls back to the 3-month average when the target-12 month or every pair
    --   is missing, any input is <= 0 (net metering), or the ratio is outside
    --   [c_ratio_min, c_ratio_max].
    function forecast(p_bill_id in number) return t_forecast;

    -- payment rows with pay_status set (see header)
    function classify_payments(p_bill_id in number) return t_months;
    -- 'payment-panel' | 'table' | 'bar-chart' | null : where classify_payments read from
    function payment_source(p_bill_id in number) return varchar2;

    -- current_bill / units_consumed (PKR per unit); null if either is null or units <= 0
    function effective_rate(p_bill_id in number) return number;

    -- JSON helpers for facts_json
    function months_json(p_months in t_months) return clob;
    function stats_json(p_stats in t_stats) return clob;
    function forecast_json(p_fc in t_forecast) return clob;

    -- 'YYYY-MM,YYYY-MM' list of periods
    function period_list(p_months in t_months) return varchar2;

end bd_analytics;
/
