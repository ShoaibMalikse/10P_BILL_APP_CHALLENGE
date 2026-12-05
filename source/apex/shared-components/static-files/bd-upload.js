/* =============================================================================
   bd-upload.js  -  Utility Bill Decoder (APEX app 102)
   Client-side image preparation, chunked upload, and the Upload / Batch widgets.
   Namespace: window.bd.upload. Depends on bd-app.js (bd.call, bd.widgets).
   ========================================================================== */
(function (window, document) {
    "use strict";

    var bd = window.bd = window.bd || {};
    bd.widgets = bd.widgets || {};
    var up = bd.upload = bd.upload || {};

    var MAX_SIDE = 2400;
    var MAX_ORIG_BYTES = 3 * 1024 * 1024;
    var CHUNK = 30000;

    function loadBitmap(file) {
        if (window.createImageBitmap) {
            return window.createImageBitmap(file, { imageOrientation: "from-image" });
        }
        return new Promise(function (resolve, reject) {
            var url = URL.createObjectURL(file);
            var img = new Image();
            img.onload = function () { resolve(img); };
            img.onerror = function () { reject(new Error("This file could not be read as an image.")); };
            img.src = url;
        });
    }

    function cropToBlob(bmp, sy, sh, maxSide) {
        var w = bmp.width;
        var scale = Math.min(1, maxSide / Math.max(w, sh));
        var c = document.createElement("canvas");
        c.width = Math.round(w * scale);
        c.height = Math.round(sh * scale);
        c.getContext("2d").drawImage(bmp, 0, sy, w, sh, 0, 0, c.width, c.height);
        return new Promise(function (resolve) { c.toBlob(resolve, "image/jpeg", 0.88); });
    }

    function blobToChunks(blob) {
        return new Promise(function (resolve, reject) {
            var r = new FileReader();
            r.onload = function () {
                var b64 = String(r.result).split(",")[1] || "";
                var parts = [];
                for (var i = 0; i < b64.length; i += CHUNK) { parts.push(b64.substr(i, CHUNK)); }
                resolve(parts);
            };
            r.onerror = function () { reject(new Error("The image could not be read.")); };
            r.readAsDataURL(blob);
        });
    }

    function sendPart(kind, blob) {
        return blobToChunks(blob).then(function (chunks) {
            return bd.call("UPLOAD_PART", { x01: kind, f01: chunks });
        });
    }

    /** Prepare (EXIF fix, resize, top/bottom tiles) and stage the images of one file. */
    up.stage = function (file) {
        if (!/^image\/(png|jpeg|jpg)$/i.test(file.type)) {
            return Promise.reject(new Error(file.name + " is not a PNG or JPEG image."));
        }
        return bd.call("UPLOAD_PART", { x02: "RESET" }).then(function () {
            return loadBitmap(file);
        }).then(function (bmp) {
            var h = bmp.height;
            var tileH = Math.round(h * 0.55);
            return Promise.all([
                cropToBlob(bmp, 0, h, MAX_SIDE),
                cropToBlob(bmp, 0, tileH, MAX_SIDE),
                cropToBlob(bmp, h - tileH, tileH, MAX_SIDE)
            ]);
        }).then(function (b) {
            var seq = Promise.resolve();
            if (file.size <= MAX_ORIG_BYTES) { seq = seq.then(function () { return sendPart("ORIG", file); }); }
            return seq.then(function () { return sendPart("PROC", b[0]); })
                .then(function () { return sendPart("TILE1", b[1]); })
                .then(function () { return sendPart("TILE2", b[2]); });
        });
    };

    /** Stage and create one bill. opts: {runId, start}. Resolves with the create response. */
    up.uploadFile = function (file, opts) {
        var o = opts || {};
        return up.stage(file).then(function () {
            return bd.call("CREATE_BILL", {
                x01: file.name,
                x02: file.type,
                x03: o.runId || "",
                x04: o.start ? "Y" : "N"
            });
        });
    };

    function readText(file) {
        return new Promise(function (resolve, reject) {
            var r = new FileReader();
            r.onload = function () { resolve(String(r.result)); };
            r.onerror = function () { reject(new Error("The file could not be read.")); };
            r.readAsText(file, "utf-8");
        });
    }

    function textChunks(text) {
        var parts = [];
        for (var i = 0; i < text.length; i += CHUNK) { parts.push(text.substr(i, CHUNK)); }
        return parts;
    }

    /* ------------------------------------------------------------------ */
    /* Home: single upload                                                 */
    /* ------------------------------------------------------------------ */
    bd.widgets.upload = function (root) {
        var zone = root.querySelector(".bd-dropzone");
        var fileIn = root.querySelector("[data-bd-file]");
        var camIn = root.querySelector("[data-bd-camera]");
        var camBtn = root.querySelector("[data-bd-camera-btn]");
        var prev = root.querySelector("[data-bd-preview]");
        var prevImg = root.querySelector("[data-bd-preview-img]");
        var prevName = root.querySelector("[data-bd-preview-name]");
        var stepper = root.querySelector("[data-bd-stepper]");
        var msg = root.querySelector("[data-bd-msg]");
        var busy = false;

        function setStep(idx) {
            Array.prototype.forEach.call(stepper.children, function (li, i) {
                li.className = i < idx ? "is-done" : i === idx ? "is-active" : "";
                if (i === idx) { li.setAttribute("aria-current", "step"); } else { li.removeAttribute("aria-current"); }
            });
        }
        function handle(file) {
            if (!file || busy) { return; }
            busy = true;
            bd.util.showError(root, "");
            prevImg.src = URL.createObjectURL(file);
            prevName.textContent = file.name;
            prev.hidden = false;
            stepper.hidden = false;
            setStep(0);
            msg.textContent = "Uploading " + file.name + "...";
            up.uploadFile(file, { start: true }).then(function (res) {
                setStep(1);
                msg.textContent = "Reading the bill. This takes up to a minute.";
                return bd.pollBill(res.bill_id, function (bill, idx) {
                    setStep(Math.max(1, idx));
                    msg.textContent = bill.step || "Working...";
                });
            }).then(function (res) {
                if (res.bill && res.bill.status === "ERROR") {
                    stepper.hidden = true;
                    bd.util.showError(root, res.bill.error_message || "This bill could not be processed.");
                    msg.textContent = "";
                    busy = false;
                } else {
                    setStep(4);
                    window.location.href = res.detail_url;
                }
            }).catch(function (err) {
                stepper.hidden = true;
                msg.textContent = "";
                bd.util.showError(root, err.message);
                busy = false;
            });
        }
        zone.addEventListener("click", function () { fileIn.click(); });
        zone.addEventListener("keydown", function (ev) {
            if (ev.key === "Enter" || ev.key === " ") { ev.preventDefault(); fileIn.click(); }
        });
        ["dragenter", "dragover"].forEach(function (n) {
            zone.addEventListener(n, function (ev) { ev.preventDefault(); zone.classList.add("is-over"); });
        });
        ["dragleave", "drop"].forEach(function (n) {
            zone.addEventListener(n, function (ev) { ev.preventDefault(); zone.classList.remove("is-over"); });
        });
        zone.addEventListener("drop", function (ev) { handle(ev.dataTransfer.files[0]); });
        fileIn.addEventListener("change", function () { handle(fileIn.files[0]); });
        camIn.addEventListener("change", function () { handle(camIn.files[0]); });
        camBtn.addEventListener("click", function () { camIn.click(); });
    };

    /* ------------------------------------------------------------------ */
    /* Batch                                                               */
    /* ------------------------------------------------------------------ */
    bd.widgets.batch = function (root) {
        var zone = root.querySelector("[data-bd-batch-drop]");
        var filesIn = root.querySelector("[data-bd-batch-files]");
        var countEl = root.querySelector("[data-bd-batch-count]");
        var startBtn = root.querySelector("[data-bd-batch-start]");
        var msg = root.querySelector("[data-bd-batch-msg]");
        var bar = root.querySelector("[data-bd-batch-bar]");
        var fill = root.querySelector("[data-bd-batch-fill]");
        var grid = root.querySelector("[data-bd-batch-grid]");
        var rows = root.querySelector("[data-bd-batch-rows]");
        var dls = root.querySelector("[data-bd-batch-downloads]");
        var val = root.querySelector("[data-bd-batch-validation]");
        var files = [];
        var runId = null;

        function setFiles(list) {
            files = Array.prototype.filter.call(list, function (f) { return /^image\/(png|jpe?g)$/i.test(f.type); });
            countEl.textContent = files.length ? files.length + " image(s) chosen." : "No PNG or JPEG files in that selection.";
            startBtn.disabled = files.length === 0;
        }
        function renderRun(run) {
            var total = run.total || 0;
            fill.style.width = total ? Math.round(100 * (run.done + run.errors) / total) + "%" : "0%";
            rows.textContent = "";
            (run.bills || []).forEach(function (b) {
                var tr = document.createElement("tr");
                tr.appendChild(bd.util.el("td", "", b.bill_code));
                var td = document.createElement("td");
                var cls = b.status === "ANSWERED" ? "bd-badge--ok" : b.status === "ERROR" ? "bd-badge--danger" : "bd-badge--warn";
                td.appendChild(bd.util.el("span", "bd-badge " + cls, b.status));
                tr.appendChild(td);
                tr.appendChild(bd.util.el("td", "", b.error_message || ""));
                rows.appendChild(tr);
            });
            msg.textContent = "Run " + run.run_id + ": " + run.status + " - " + run.done + " of " + total + " done, " + run.errors + " failed.";
        }
        function showValidation(v) {
            val.textContent = "";
            val.appendChild(bd.util.el("h3", "bd-h3", "CSV validation: " + (v.ok ? "all checks passed" : "needs attention")));
            var ul = bd.util.el("ul", "bd-checks");
            (v.checks || []).forEach(function (c) {
                var li = bd.util.el("li", "bd-checks__item");
                var ok = String(c.status).toLowerCase() === "pass" || c.status === true;
                li.appendChild(bd.util.el("span", "bd-badge " + (ok ? "bd-badge--ok" : "bd-badge--danger"), ok ? "Pass" : "Fail"));
                li.appendChild(document.createTextNode(" " + c.name + (c.detail ? " - " + c.detail : "")));
                ul.appendChild(li);
            });
            val.appendChild(ul);
            val.hidden = false;
        }
        function poll() {
            bd.call("RUN_STATUS", { x01: runId }).then(function (res) {
                renderRun(res.run);
                if (res.run.status === "RUNNING" || res.run.status === "QUEUED") {
                    window.setTimeout(poll, 4000);
                } else {
                    dls.hidden = false;
                    startBtn.disabled = false;
                    return bd.call("RUN_VALIDATE", { x01: runId }).then(function (v) { showValidation(v.validation); });
                }
            }).catch(function (err) {
                bd.util.showError(root, err.message);
                startBtn.disabled = false;
            });
        }
        function start() {
            startBtn.disabled = true;
            bd.util.showError(root, "");
            dls.hidden = true;
            val.hidden = true;
            var t1 = root.querySelector("[data-bd-tpl1]").files[0];
            var t2 = root.querySelector("[data-bd-tpl2]").files[0];
            var tplData = Promise.resolve({});
            if (t1 && t2) {
                tplData = Promise.all([readText(t1), readText(t2)]).then(function (t) {
                    return { f01: textChunks(t[0]), f02: textChunks(t[1]) };
                });
            }
            tplData.then(function (d) { return bd.call("RUN_CREATE", d); }).then(function (res) {
                runId = res.run_id;
                var chain = Promise.resolve();
                files.forEach(function (f, i) {
                    chain = chain.then(function () {
                        msg.textContent = "Uploading " + (i + 1) + " of " + files.length + ": " + f.name;
                        return up.uploadFile(f, { runId: runId, start: false });
                    });
                });
                return chain;
            }).then(function () {
                bar.hidden = false;
                grid.hidden = false;
                return bd.call("RUN_START", { x01: runId });
            }).then(poll).catch(function (err) {
                bd.util.showError(root, err.message);
                startBtn.disabled = false;
            });
        }
        function download(level) {
            bd.call("CSV", { x01: level, x02: runId }).then(function (res) {
                var blob = new Blob([res.csv], { type: "text/csv;charset=utf-8" });
                var a = document.createElement("a");
                a.href = URL.createObjectURL(blob);
                a.download = res.filename;
                document.body.appendChild(a);
                a.click();
                a.remove();
            }).catch(function (err) { bd.util.showError(root, err.message); });
        }

        zone.addEventListener("click", function () { filesIn.click(); });
        zone.addEventListener("keydown", function (ev) {
            if (ev.key === "Enter" || ev.key === " ") { ev.preventDefault(); filesIn.click(); }
        });
        ["dragenter", "dragover"].forEach(function (n) {
            zone.addEventListener(n, function (ev) { ev.preventDefault(); zone.classList.add("is-over"); });
        });
        ["dragleave", "drop"].forEach(function (n) {
            zone.addEventListener(n, function (ev) { ev.preventDefault(); zone.classList.remove("is-over"); });
        });
        zone.addEventListener("drop", function (ev) { setFiles(ev.dataTransfer.files); });
        filesIn.addEventListener("change", function () { setFiles(filesIn.files); });
        startBtn.addEventListener("click", start);
        root.addEventListener("click", function (ev) {
            var b = ev.target.closest("[data-bd-download]");
            if (b) { download(b.getAttribute("data-bd-download")); }
        });
    };

})(window, document);
