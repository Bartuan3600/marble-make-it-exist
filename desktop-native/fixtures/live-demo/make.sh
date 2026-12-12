#!/bin/sh
# Remakes the three logs of the live demo, with made-up past rows. Needs Numbers and Automation permission.
#   sh desktop-native/fixtures/live-demo/make.sh
# The history Eti shows in the demo (table-runs.json, learned-routines.json, own-rules.json) names the same rows.
# habits.json is what the real learning code keeps after those Goods in rows: ETC_WRITE_DEMO_HABITS=1 swift test --filter LiveDemo
set -eu
here=$(cd "$(dirname "$0")" && pwd)
osascript -l JavaScript - "$here" <<'END'
function run(argv) {
    const app = ['com.apple.Numbers', 'com.apple.iWork.Numbers'].map(id => { try { const a = Application(id); a.name(); return a } catch (e) { return null } }).find(a => a)
    const logs = {
        'Commission log': [['Statement', 'Insurer', 'Period', 'Commission'],
            ['COM-1081', 'Nordlicht', 'Sep 2026', '€1,105.00'], ['COM-1082', 'Alpenrose', 'Sep 2026', '€790.00'],
            ['COM-1083', 'Hafenblick', 'Sep 2026', '€2,040.00'], ['COM-1084', 'Meridian', 'Sep 2026', '€612.50'],
            ['COM-1091', 'Nordlicht', 'Oct 2026', '€1,180.00'], ['COM-1092', 'Alpenrose', 'Oct 2026', '€815.50'],
            ['COM-1093', 'Hafenblick', 'Oct 2026', '€2,205.00'], ['COM-1094', 'Meridian', 'Oct 2026', '€598.00']],
        'Invoice log': [['Invoice', 'Supplier', 'Date', 'Amount'],
            ['INV-287', 'Papierhaus Quendel', '2026-10-06', '€142.80'], ['INV-291', 'Studio Farnkraut', '2026-10-19', '€357.00'],
            ['INV-294', 'Papierhaus Quendel', '2026-11-04', '€98.20'], ['INV-298', 'Studio Farnkraut', '2026-11-18', '€357.00']],
        'Goods in': [['Note', 'From', 'Delivered', 'Order'],
            ['DN-181', 'Birch Logistics', '2026-10-05', 'PO-820'],
            ['DN-185', 'Elm Freight', '2026-10-12', 'PO-832'],
            ['DN-189', 'Fern Cargo', '2026-10-19', 'PO-844'],
            ['DN-193', 'Ochre Haulage', '2026-10-26', 'PO-856'],
            ['DN-197', 'Elm Freight', '2026-11-02', 'PO-868']],
    }
    for (const name in logs) {
        const rows = logs[name]
        const doc = app.Document().make()
        const table = doc.sheets[0].tables[0]
        table.name = name
        table.footerRowCount = 0
        table.headerColumnCount = 0
        table.headerRowCount = 1
        table.columnCount = 4
        table.rowCount = rows.length + 6
        table.cellRange.format = 'text'
        rows.forEach((row, r) => row.forEach((value, c) => { table.rows[r].cells[c].value = value }))
        doc.save({in: Path(argv[0] + '/' + name + '.numbers')})
        doc.close({saving: 'no'})
    }
}
END
