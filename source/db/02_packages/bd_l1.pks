create or replace package bd_l1
authid definer
as
    ----------------------------------------------------------------------------
    -- BD_L1  --  the exact Level 1 JSON object of one bill (brief §1.1)
    --
    -- 18 keys, always present, in this order:
    --   provider, tariff, sanctioned_load_kw, bill_month, reading_date,
    --   issue_date, due_date, previous_reading, current_reading,
    --   units_consumed, charges, total_charges, taxes, total_taxes,
    --   current_bill, arrears, payable_within_due_date, payable_after_due_date
    -- Built with JSON_OBJECT ... NULL ON NULL RETURNING CLOB: numbers are JSON
    -- numbers, null is null, empty lists are [], one line, byte-stable.
    --
    -- Sources: BD_FIELD (scalars), BD_CHARGE_LINE / BD_TAX_LINE (include_in_l1
    -- = 'Y', non-zero, ordered by seq), BD_METER_REGISTER, BD_LATE_TIER,
    -- BD_BILL (provider fallback = provider_hint, layout_family, extract_json).
    --
    -- design-decisions.md rules applied here:
    --   2  more than one meter register -> previous/current_reading null
    --      (units_consumed stays the printed billed units, or null)
    --   3  layout B/C/E -> total_charges null, taxes []
    --   4  KE Net Metering Benefit is never a charge (include_in_l1 = 'N')
    --   5  payable_after_due_date = the highest printed late payable (field or
    --      tiers); null when only text such as NOT TO BE PAID is printed
    --
    -- Error codes: BD-00402 bill not found
    ----------------------------------------------------------------------------

    -- single-line Level 1 JSON
    function to_json(p_bill_id in number) return clob;

    -- same object, pretty-printed (for the UI / debugging)
    function to_json_pretty(p_bill_id in number) return clob;

    -- stores to_json in BD_BILL.l1_json. Does not commit.
    procedure store(p_bill_id in number);

end bd_l1;
/
