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
