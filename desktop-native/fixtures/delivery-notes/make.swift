// Made-up delivery notes to show how Eti learns a task: swift make.swift (writes the PDFs next to this file)
import AppKit
import CoreText

let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let notes = [("DN-201", "Birch Logistics", "3 November 2026", "PO-881"), ("DN-202", "Elm Freight", "4 November 2026", "PO-884"),
             ("DN-203", "Fern Cargo", "6 November 2026", "PO-890"), ("DN-204", "Ochre Haulage", "9 November 2026", "PO-893"),
             ("DN-205", "Birch Logistics", "10 November 2026", "PO-897")]
for (number, sender, date, order) in notes {
    var page = CGRect(x: 0, y: 0, width: 595, height: 842)
    let url = folder.appendingPathComponent("\(number) \(sender).pdf")
    let context = CGContext(url as CFURL, mediaBox: &page, nil)!
    context.beginPDFPage(nil)
    func draw(_ text: String, _ y: CGFloat, _ size: CGFloat, bold: Bool = false) {
        context.textPosition = CGPoint(x: 64, y: y)
        let font = NSFont(name: bold ? "Helvetica-Bold" : "Helvetica", size: size)!
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font])), context)
    }
    draw(sender, 770, 13)
    draw("Delivery note", 710, 26, bold: true)
    for (i, line) in ["Delivery note no.: \(number)", "Sender: \(sender)", "Delivery date: \(date)", "Order no.: \(order)"].enumerated() {
        draw(line, 650 - CGFloat(i) * 26, 13)
    }
    draw("Please check the goods on arrival. Fictional sample.", 500, 11)
    context.endPDFPage()
    context.closePDF()
}
