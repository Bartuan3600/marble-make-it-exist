// Run the actual embedded script against synthetic Numbers objects. No Apple Events.
const fs = require("node:fs");
const path = require("node:path");
const assert = require("node:assert/strict");
const swift = fs.readFileSync(path.join(__dirname, "../Sources/PipCore/NumbersDocument.swift"), "utf8");
const body = swift.split('static let script = #"""')[1].split('"""#')[0];
const run = new Function("ObjC", "$", "Application", body + "\nreturn run()");
const headers = ["Invoice", "Vendor"];
const file = "/tmp/Synthetic.numbers";
const row = ["INV-2", "Maple"];
const initial = ["INV-1", "Blue"];
const snapshot = (table, rows) => ({ documentID: file, sheet: "Ledger", table, headers, rows: structuredClone(rows) });
const source = snapshot("Source", [initial, row]);

function scenario(mode) {
    const rows = [initial.slice()];
    const writes = [];
    let front = true;
    const table = name => {
        const data = name === "Log" ? rows : source.rows;
        return {
            name: () => name, locked: () => false, headerRowCount: () => 1, footerRowCount: () => 0,
            get rowCount() { return () => data.length + 1; },
            set rowCount(n) {
                if (n === data.length + 2) {
                    data.push(["", ""]);
                    if (mode === "blank") front = false;
                } else if (n === data.length) data.pop();
                else throw Error("unsafe resize");
            },
            columnCount: () => 2, columns: [],
            rows: [headers, ...data].map(r => ({
                cells: r.map((_, j) => ({
                    get value() {
                        return () => {
                            if (mode === "readFailure" && writes.length === 2) throw Error("interrupted read");
                            return r[j];
                        };
                    },
                    set value(x) {
                        r[j] = x;
                        writes.push(j);
                        if (mode === "uncertain" && j === 0) throw Error("no reply to setter");
                        if (mode === "midRow" && j === 0) front = false;
                        if (mode === "after" && j === 1) front = false;
                    },
                    formula: () => "", format: () => "text"
                }))
            }))
        };
    };
    const sheet = {name: () => mode === "otherSheet" ? "Other" : "Ledger", tables: {byName: table}};
    const app = { running: () => true, frontmost: () => true,
        documents: [{file: () => mode === "otherFile" ? "Other" : file, activeSheet: () => sheet}] };
    function invoke(extra) {
        const request = {path: file, sheet: "Ledger", table: "Log", expected: snapshot("Log", rows), ...extra};
        const bridge = {
            NSWorkspace: {sharedWorkspace: {frontmostApplication: {
                get bundleIdentifier() { return front && mode !== "otherApp" ? "com.apple.Numbers" : "other"; }
            }}},
            NSFileHandle: {fileHandleWithStandardInput: {}},
            NSString: {alloc: {initWithDataEncoding: () => JSON.stringify(request)}}
        };
        return JSON.parse(run({import: () => {}, unwrap: x => x}, bridge, () => app));
    }
    const write = {row: 3, values: row, source, amounts: [null, null]};
    const result = invoke({...write, append: true});
    if (mode.startsWith("other")) {
        assert.equal(result, "notFront");
        assert.deepEqual(rows, [initial]);
        return;
    }
    if (["after", "readFailure", "uncertain"].includes(mode)) {
        assert.equal(result, "awaitReadback");
        assert.deepEqual(writes, mode === "uncertain" ? [0] : [0, 1]);
        return;
    }
    if (mode === "midRow" || mode === "blank") {
        const columns = mode === "midRow" ? 1 : 0;
        assert.equal(result, "partial:" + columns);
        front = true;
        assert.deepEqual(invoke({...write, resume: columns}).rows, [initial, row]);
    } else assert.deepEqual(result.rows, [initial, row]);
    assert.deepEqual(writes, [0, 1]);
    assert.deepEqual(invoke({remove: true}).rows, [initial]);
}
for (const mode of ["normal", "otherFile", "otherSheet", "otherApp", "blank", "midRow", "after", "readFailure", "uncertain"]) {
    scenario(mode);
}
console.log("Numbers JXA simulation: 9 scenarios passed.");

// A physical fourth column must never be selected for writes. Read a numeric third
// column too, so trimming raw numeric sidecars is exercised alongside the display.
function trailing(mode) {
    const cells = [["ID", "Vendor", "Total", ""], ["A1", "Blue", 1840, ""], ["", "", "", ""]];
    const writes = [];
    if (mode === "two") cells.forEach(r => r.push(""));
    if (mode === "interior") cells[0][1] = "";
    if (mode === "text") cells[1][3] = "unrelated";
    if (mode === "space") cells[1][3] = " ";
    if (mode === "zero") cells[1][3] = 0;
    if (mode === "named") cells[0][3] = "Notes";
    const table = {
        name: () => "Log", locked: () => mode === "locked",
        headerRowCount: () => 1, footerRowCount: () => 0,
        columnCount: () => cells[0].length, rowCount: () => cells.length, columns: [],
        rows: cells.map((r, i) => ({cells: r.map((_, j) => ({
            get value() { return () => r[j]; },
            set value(x) { writes.push(j); r[j] = x; },
            formula: () => mode === "formula" && i === 1 && j === 3 ? "=EMPTY()" : "",
            format: () => mode === "format" && j === 3 ? "checkbox" : "automatic",
            formattedValue: () => String(r[j])
        }))}))
    };
    const sheet = {name: () => "Ledger", tables: {byName: () => table}};
    const app = {running: () => true, frontmost: () => true,
        documents: [{file: () => file, activeSheet: () => sheet}]};
    function invoke(extra = {}) {
        const request = {path: file, sheet: "Ledger", table: "Log", ...extra};
        const bridge = {
            NSWorkspace: {sharedWorkspace: {frontmostApplication: {bundleIdentifier: "com.apple.Numbers"}}},
            NSFileHandle: {fileHandleWithStandardInput: {}},
            NSString: {alloc: {initWithDataEncoding: () => JSON.stringify(request)}}
        };
        return JSON.parse(run({import: () => {}, unwrap: x => x}, bridge, () => app));
    }
    const before = invoke();
    if (["text", "space", "zero", "interior"].includes(mode)) return assert.equal(before, "header");
    if (["formula", "format", "locked"].includes(mode)) return assert.equal(before, mode);
    if (mode === "named") return assert.deepEqual(before.headers, cells[0]);
    assert.deepEqual(before.headers, ["ID", "Vendor", "Total"]);
    assert.deepEqual(before.numbers, {0: [null, null, 1840]});
    const write = {row: 3, values: ["A2", "Maple", "35"], amounts: [null, null, {value: 35}]};
    if (mode === "edited") {
        cells[2][3] = "manual";
        assert.equal(invoke({...write, expected: before}), "header");
        assert.deepEqual(writes, []);
        return;
    }
    const filled = invoke({...write, expected: before});
    assert.deepEqual(filled.rows[1], write.values);
    assert.deepEqual(invoke({...write, expected: filled, values: ["", "", ""]}), before);
    assert.deepEqual(writes, [0, 1, 2, 0, 1, 2]);
    assert.ok(cells.every(r => r.slice(3).every(v => v === "")));
}
for (const mode of ["one", "two", "text", "space", "zero", "named", "interior", "formula", "format", "locked", "edited"]) {
    trailing(mode);
}
console.log("Numbers trailing-column simulation: 11 scenarios passed.");
