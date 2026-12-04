# Design decisions (feeds the README "Design decisions" section)

Each rule applies the same way to every bill. Where a rule was settled on a training bill, that bill is named as the evidence.

1. **Level 1 has 18 keys.** The brief's prose says "19", but its key list (and the participant guide's) has 18.
2. **Multi-register meters** (KE peak/off-peak or import registers, LESCO net-metering rows): `previous_reading` and `current_reading` are `null`, because no single printed reading exists. `units_consumed` is the printed billed-units figure. If none is printed (LESCO net-metering photo, training bill LESCO_0005), it is `null`, not computed from the registers.
3. **IESCO/LESCO navy format:** `charges` = energy (Total Electricity Charges), subsidy (negative, if non-zero) and fpa (Total FPA, if non-zero). `total_charges` = `null`, because no charges subtotal is printed that matches these lines. `taxes` = `[]` and `total_taxes` = the single Taxes figure.
4. **KE Net Metering Benefit** is printed outside the charges subtotal, so it is not a charge. It is kept in the detail tables and cited in Q1.
5. **Net-metered or zero-due bills:** payable amounts are taken from the Amount Due tile or stub as printed (e.g. `0`). Where the after-due-date cell prints text such as "NOT TO BE PAID" instead of an amount, `payable_after_due_date` = `null` (not printed).
6. **Arrears with an age suffix** (`39411 / 2`): the amount before the slash is used. The Grand Total minus the Current Bill confirms it.
7. **Values printed on the bill that don't add up** are kept as printed and flagged by validation, never corrected (e.g. IESCO_0004's Current Bill is 1 PKR off the sum of its components).
8. **History windows:** history is stored exactly as printed. Each Level 2 answer states its window: the printed history months, with or without the current month. Where the result differs between the two, the answer gives both.
