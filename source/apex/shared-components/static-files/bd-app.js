/* =============================================================================
   bd-app.js  -  Utility Bill Decoder (APEX app 102)
   App-wide helpers under the window.bd namespace, and the page widgets.
   Widgets are wired from data attributes: [data-bd-widget="viewer|poll|ask|admin"].
   Upload and batch widgets live in bd-upload.js (bd.upload).
   Loaded app-wide from application.apx (javaScript.fileUrls -> #APP_FILES#).
   ========================================================================== */
(function (window, document) {
    "use strict";

    var bd = window.bd = window.bd || {};
    bd.util = bd.util || {};
    bd.widgets = bd.widgets || {};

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

    /** Escape text for safe insertion as HTML. */
    bd.util.esc = function (text) {
        var d = document.createElement("div");
        d.textContent = text === null || text === undefined ? "" : String(text);
        return d.innerHTML;
    };

    /** Create an element: bd.util.el("div", "bd-msg", "text"). */
    bd.util.el = function (tag, cls, text) {
        var n = document.createElement(tag);
        if (cls) { n.className = cls; }
        if (text !== undefined) { n.textContent = text; }
        return n;
    };

    /**
     * Call an Ajax callback process of the current page.
     * Resolves with the parsed JSON when "ok" is true; rejects with an Error
     * carrying the friendly message otherwise. Data keys: x01..x10, f01..f02 (arrays).
     */
    bd.call = function (name, data) {
        return new Promise(function (resolve, reject) {
            apex.server.process(name, data || {}, {
                dataType: "json",
                success: function (res) {
                    if (res && res.ok) {
                        resolve(res);
                    } else {
                        reject(new Error((res && res.message) || "Something went wrong. Please try again."));
                    }
                },
                error: function () {
                    reject(new Error("The server could not be reached. Please check your connection and try again."));
                }
            });
        });
    };

    bd.util.showError = function (container, message) {
        var box = container.querySelector("[data-bd-error]");
        if (!box) { return; }
        box.textContent = message || "";
        box.hidden = !message;
    };

    /* ------------------------------------------------------------------ */
    /* Bill progress: poll BILL_STATUS until the bill is final.            */
    /* ------------------------------------------------------------------ */
    var STEP_TEXT = {
        NEW: "Bill uploaded, waiting to start",
        EXTRACTING: "Reading the bill",
        EXTRACTED: "Checking the numbers",
        VALIDATED: "Checking the numbers",
        ANSWERING: "Answering the 12 questions"
    };
    var STEP_INDEX = { NEW: 0, EXTRACTING: 1, EXTRACTED: 2, VALIDATED: 2, ANSWERING: 3, ANSWERED: 4 };

    /**
     * Poll a bill until ANSWERED or ERROR. onUpdate(bill, stepIndex) is called on every poll.
     * Resolves with the final status response.
     */
    bd.pollBill = function (billId, onUpdate) {
        return new Promise(function (resolve, reject) {
            var misses = 0;
            function tick() {
                bd.call("BILL_STATUS", { x01: billId }).then(function (res) {
                    var st = res.bill && res.bill.status;
                    misses = 0;
                    if (onUpdate) { onUpdate(res.bill, STEP_INDEX[st] === undefined ? 0 : STEP_INDEX[st], res); }
                    if (st === "ANSWERED" || st === "ERROR") {
                        resolve(res);
                    } else {
                        window.setTimeout(tick, 3000);
                    }
                }, function (err) {
                    misses += 1;
                    if (misses >= 5) { reject(err); } else { window.setTimeout(tick, 4000); }
                });
            }
            tick();
        });
    };

    bd.widgets.poll = function (root) {
        var billId = root.getAttribute("data-bd-bill");
        var stepEl = root.querySelector("[data-bd-step]");
        bd.pollBill(billId, function (bill) {
            if (stepEl) { stepEl.textContent = STEP_TEXT[bill.status] || bill.step || "Working on this bill"; }
        }).then(function () {
            window.location.reload();
        }, function (err) {
            root.textContent = err.message;
        });
    };

    /* ------------------------------------------------------------------ */
    /* Image viewer: zoom, rotate, reset.                                  */
    /* ------------------------------------------------------------------ */
    bd.widgets.viewer = function (root) {
        var img = root.querySelector(".bd-viewer__img");
        var msg = root.querySelector(".bd-viewer__msg");
        var state = { zoom: 1, rot: 0 };

        function apply() {
            img.style.transform = "rotate(" + state.rot + "deg) scale(" + state.zoom + ")";
        }
        root.addEventListener("click", function (ev) {
            var btn = ev.target.closest("[data-bd-zoom]");
            if (!btn) { return; }
            var a = btn.getAttribute("data-bd-zoom");
            if (a === "in") { state.zoom = Math.min(4, state.zoom + 0.25); }
            if (a === "out") { state.zoom = Math.max(0.5, state.zoom - 0.25); }
            if (a === "rotate") { state.rot = (state.rot + 90) % 360; }
            if (a === "reset") { state.zoom = 1; state.rot = 0; }
            apply();
        });
        bd.call("IMAGE", { x01: root.getAttribute("data-bd-bill") }).then(function (res) {
            img.src = res.src;
            img.hidden = false;
            msg.hidden = true;
        }, function (err) {
            msg.textContent = err.message;
        });
    };

    /* ------------------------------------------------------------------ */
    /* Ask: chat for one bill.                                             */
    /* ------------------------------------------------------------------ */
    bd.widgets.ask = function (root) {
        var billId = root.getAttribute("data-bd-bill");
        var form = root.querySelector("[data-bd-ask-form]");
        var input = root.querySelector("#bd-ask-input");
        var log = root.querySelector(".bd-chat__log");
        var select = root.querySelector("[data-bd-bill-select]");
        var busy = false;

        function addMsg(cls, text) {
            var empty = log.querySelector("[data-bd-empty]");
            if (empty) { empty.remove(); }
            var m = bd.util.el("div", "bd-msg " + cls, text);
            log.appendChild(m);
            m.scrollIntoView({ block: "nearest" });
            return m;
        }
        function ask(question) {
            if (busy || !question) { return; }
            busy = true;
            input.value = "";
            addMsg("bd-msg--q", question);
            var pending = addMsg("bd-msg--a bd-msg--pending", "Thinking...");
            var btn = form.querySelector("[data-bd-ask-send]");
            btn.disabled = true;
            bd.call("ASK", { x01: billId, x02: question }).then(function (res) {
                var r = res.result || {};
                pending.className = "bd-msg bd-msg--a";
                pending.textContent = r.answer || "No answer was returned.";
                if (r.is_estimate === "Y") {
                    pending.appendChild(document.createTextNode(" "));
                    pending.appendChild(bd.util.el("span", "bd-badge bd-badge--estimate", "Estimate"));
                }
                if (r.method_note) {
                    var d = bd.util.el("details", "bd-details");
                    d.appendChild(bd.util.el("summary", "", "How we calculated this"));
                    d.appendChild(bd.util.el("p", "", r.method_note));
                    pending.appendChild(d);
                }
            }, function (err) {
                pending.className = "bd-msg bd-msg--a bd-msg--error";
                pending.setAttribute("role", "alert");
                pending.textContent = err.message;
            }).then(function () {
                busy = false;
                btn.disabled = false;
                input.focus();
            });
        }
        // not a <form>: APEX wraps the page in its own form, and nested forms are dropped
        form.querySelector("[data-bd-ask-send]").addEventListener("click", function () {
            ask(input.value.trim());
        });
        input.addEventListener("keydown", function (ev) {
            if (ev.key === "Enter") {
                ev.preventDefault();   // Enter would submit the APEX page form
                ask(input.value.trim());
            }
        });
        root.addEventListener("click", function (ev) {
            var chip = ev.target.closest("[data-bd-chip]");
            if (chip) { ask(chip.getAttribute("data-bd-chip")); }
        });
        if (select) {
            select.addEventListener("change", function () {
                var opt = select.options[select.selectedIndex];
                window.location.href = opt.getAttribute("data-url");
            });
        }
    };

    /* ------------------------------------------------------------------ */
    /* Admin: provider switch and connectivity test.                       */
    /* ------------------------------------------------------------------ */
    bd.widgets.admin = function (root) {
        var out = root.querySelector("[data-bd-ping-out]");
        root.addEventListener("click", function (ev) {
            var prov = ev.target.closest("[data-bd-provider]");
            var ping = ev.target.closest("[data-bd-ping]");
            var del = ev.target.closest("[data-bd-delete-failed]");
            if (del) {
                var delOut = root.querySelector("[data-bd-delete-out]");
                if (!window.confirm("Delete every failed upload? Their images and data are removed; this cannot be undone.")) { return; }
                del.disabled = true;
                delOut.textContent = "Deleting failed uploads...";
                bd.call("DELETE_FAILED").then(function (res) {
                    delOut.textContent = res.deleted + " failed upload(s) deleted.";
                    root.querySelector("[data-bd-failed-count]").textContent = "0";
                }, function (err) {
                    delOut.textContent = err.message;
                    del.disabled = false;
                });
            } else if (prov) {
                prov.disabled = true;
                out.textContent = "Switching provider...";
                bd.call("SET_PROVIDER", { x01: prov.getAttribute("data-bd-provider") }).then(function () {
                    window.location.reload();
                }, function (err) {
                    out.textContent = err.message;
                    prov.disabled = false;
                });
            } else if (ping) {
                ping.disabled = true;
                out.textContent = "Testing the connection...";
                bd.call("PING").then(function (res) {
                    out.textContent = "Credential: " + res.preflight + " | Model call: " + res.ping;
                }, function (err) {
                    out.textContent = err.message;
                }).then(function () { ping.disabled = false; });
            }
        });
    };

    /* ------------------------------------------------------------------ */
    /* Small page helpers                                                  */
    /* ------------------------------------------------------------------ */
    function initCopy() {
        document.addEventListener("click", function (ev) {
            var btn = ev.target.closest("[data-bd-copy]");
            if (!btn) { return; }
            var target = document.querySelector(btn.getAttribute("data-bd-copy"));
            if (target && navigator.clipboard) {
                navigator.clipboard.writeText(target.textContent).then(function () {
                    btn.lastChild.textContent = " Copied";
                });
            }
        });
    }

    function initCountdown() {
        var nodes = document.querySelectorAll("[data-bd-countdown]");
        Array.prototype.forEach.call(nodes, function (n) {
            var due = new Date(n.getAttribute("data-bd-countdown") + "T23:59:59");
            if (isNaN(due.getTime())) { return; }
            var days = Math.ceil((due.getTime() - Date.now()) / 86400000);
            n.textContent = days > 1 ? days + " days left" : days === 1 ? "Due tomorrow" : days === 0 ? "Due today" : Math.abs(days) + " days overdue";
        });
    }

    bd.init = function () {
        Array.prototype.forEach.call(document.querySelectorAll("[data-bd-widget]"), function (root) {
            if (root.getAttribute("data-bd-ready")) { return; }
            var fn = bd.widgets[root.getAttribute("data-bd-widget")];
            if (fn) {
                root.setAttribute("data-bd-ready", "1");
                fn(root);
            }
        });
        initCountdown();
    };

    initCopy();
    if (document.readyState === "loading") {
        document.addEventListener("DOMContentLoaded", bd.init);
    } else {
        bd.init();
    }

})(window, document);
