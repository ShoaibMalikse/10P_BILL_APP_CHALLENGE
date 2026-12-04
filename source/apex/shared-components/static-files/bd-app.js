/* =============================================================================
   bd-app.js  -  Utility Bill Decoder (APEX app 102)
   App-wide helpers under the window.bd namespace.
   Loaded app-wide from application.apx (javaScript.fileUrls -> #APP_FILES#bd-app.js).
   Upload-specific code lives in bd-upload.js (bd.upload).
   ========================================================================== */
(function (window) {
    "use strict";

    var bd = window.bd = window.bd || {};
    bd.util = bd.util || {};

    var pkrFormatter = null;

    function getFormatter() {
        if (!pkrFormatter) {
            pkrFormatter = new Intl.NumberFormat("en-US", {
                minimumFractionDigits: 2,
                maximumFractionDigits: 2
            });
        }
        return pkrFormatter;
    }

    /**
     * Format a number as a Pakistani rupee amount, e.g. 3430.24 -> "PKR 3,430.24".
     * Negative values (credits, subsidies) keep a leading minus: "PKR -120.00".
     * Strings such as "3,430.24" or "120 CR" are accepted; a "CR" suffix means negative.
     *
     * @param {number|string|null|undefined} value  amount to format
     * @param {object} [options]
     * @param {boolean} [options.symbol=true]  prefix with "PKR "
     * @param {string}  [options.empty="—"]    text returned for null, empty or non-numeric input
     * @returns {string}
     */
    bd.util.formatPKR = function (value, options) {
        var opts = options || {};
        var empty = opts.empty !== undefined ? opts.empty : "—";
        var symbol = opts.symbol !== false;
        var num = value;

        if (value === null || value === undefined || value === "") {
            return empty;
        }
        if (typeof value === "string") {
            var s = value.trim();
            var isCredit = /\s*CR$/i.test(s);
            s = s.replace(/\s*CR$/i, "").replace(/[^0-9.\-]/g, "");
            num = parseFloat(s);
            if (isCredit && num > 0) {
                num = -num;
            }
        }
        if (typeof num !== "number" || !isFinite(num)) {
            return empty;
        }

        var text = getFormatter().format(num);
        return symbol ? "PKR " + text : text;
    };

})(window);
