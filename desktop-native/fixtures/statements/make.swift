// Makes the sample PDFs in this folder: swift fixtures/statements/make.swift [folder]
// Every company, person and number here is made up.
import AppKit

let folder = CommandLine.arguments.count > 1 ? URL(fileURLWithPath: CommandLine.arguments[1])
    : URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let ink = NSColor(white: 0.13, alpha: 1), grey = NSColor(white: 0.45, alpha: 1), hair = NSColor(white: 0.84, alpha: 1)
let left: CGFloat = 64, right: CGFloat = 531

func color(_ hex: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}

/// One A4 page, measured from the top left.
final class Page {
    let ctx: CGContext
    let family: String
    init(_ name: String, family: String) {
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        let title = (name as NSString).lastPathComponent.replacingOccurrences(of: ".pdf", with: "")
        ctx = CGContext(folder.appendingPathComponent(name) as CFURL, mediaBox: &box,
                        [kCGPDFContextTitle: title, kCGPDFContextCreator: "Sample data"] as CFDictionary)!
        self.family = family
        ctx.beginPDFPage(nil)
    }
    func text(_ s: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat = 10.5, bold: Bool = false,
              color: NSColor = ink, toRight: Bool = false, spacing: CGFloat = 0) {
        let base = NSFont(name: family, size: size)!
        let font = bold ? NSFontManager.shared.convert(base, toHaveTrait: .boldFontMask) : base
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [
            .font: font, .foregroundColor: color, .kern: spacing]))
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        ctx.textPosition = CGPoint(x: toRight ? x - width : x, y: 842 - y)
        CTLineDraw(line, ctx)
    }
    func fill(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: NSColor) {
        ctx.setFillColor(color.cgColor)
        ctx.fill(CGRect(x: x, y: 842 - y - h, width: w, height: h))
    }
    func circle(_ x: CGFloat, _ y: CGFloat, _ d: CGFloat, _ color: NSColor) {
        ctx.setFillColor(color.cgColor)
        ctx.fillEllipse(in: CGRect(x: x, y: 842 - y - d, width: d, height: d))
    }
    func rule(_ y: CGFloat, _ color: NSColor = hair, _ h: CGFloat = 0.7) { fill(left, y, right - left, h, color) }

    /// The last two columns are numbers and stand on the right.
    func table(_ y: CGFloat, _ head: [String], _ rows: [[String]], total: [String], accent: NSColor) {
        let x: [CGFloat] = [left, left + 92, left + 234, 432, right]
        func row(_ cells: [String], _ y: CGFloat, bold: Bool, _ color: NSColor, _ size: CGFloat) {
            for (i, cell) in cells.enumerated() where !cell.isEmpty {
                text(cell, x[i], y, size: size, bold: bold, color: color, toRight: i > 2)
            }
        }
        row(head, y, bold: true, accent, 9.5)
        rule(y + 9, accent, 1)
        for (i, cells) in rows.enumerated() {
            row(cells, y + 29 + CGFloat(i) * 25, bold: false, ink, 10)
            rule(y + 38 + CGFloat(i) * 25)
        }
        row(total, y + 31 + CGFloat(rows.count) * 25, bold: true, ink, 10)
    }
    func footer(_ lines: [String]) {
        rule(764)
        for (i, line) in lines.enumerated() { text(line, left, 781 + CGFloat(i) * 12, size: 8, color: grey) }
        text("Sample data", right, 781, size: 8, color: grey, toRight: true)
    }
    func save() { ctx.endPDFPage(); ctx.closePDF() }
}

func nordlicht() {
    let p = Page("Nordlicht.pdf", family: "Helvetica Neue"), blue = color(0x1D4E89)
    p.fill(0, 0, 595, 8, blue)
    p.circle(left, 48, 26, blue)
    p.circle(left + 9, 44, 24, .white)
    p.text("Nordlicht", left + 38, 70, size: 22, bold: true, color: blue)
    p.text("Broker Services, Kiel", right, 68, size: 9, color: grey, toRight: true)
    p.text("Lena Hartwig Insurance Broker", left, 126)
    p.text("Lindenhof 4, 50667 Köln", left, 141)
    p.text("Commission statement", left, 196, size: 21, bold: true)
    let facts = [("Statement no.:", "COM-1101"), ("Insurer:", "Nordlicht"), ("Period:", "November 2026"), ("Commission:", "€1,240.00")]
    for (i, f) in facts.enumerated() {
        let y = 232 + CGFloat(i) * 21, last = i == facts.count - 1
        p.text(f.0, left, y, size: 11, color: grey)
        p.text(f.1, left + 112, y, size: 11, bold: last)
    }
    p.text("Policies in this statement", left, 350, size: 12, bold: true)
    p.table(376, ["Policy", "Customer", "Product", "Premium", "Commission"],
            [["NL-20441", "Jonas Albers", "Household", "€4,800.00", "€480.00"],
             ["NL-20467", "Café Morgenrot", "Business liability", "€3,950.00", "€395.00"],
             ["NL-20502", "Mira Solberg", "Building", "€3,650.00", "€365.00"]],
            total: ["Total", "", "", "€12,400.00", "€1,240.00"], accent: blue)
    p.text("We will transfer the amount to your account within ten days.", left, 530)
    p.text("Questions? Write to your contact at Nordlicht and name the number above.", left, 546)
    p.footer(["Nordlicht is a made-up insurer. This document has no legal meaning."])
    p.save()
}

func alpenrose() {
    let p = Page("Alpenrose.pdf", family: "Georgia"), rose = color(0xA63A50)
    p.text("Alpenrose", 297.5 - 62, 76, size: 27, color: rose)
    p.text("MAKLERBETREUUNG", 297.5 - 62, 95, size: 8.5, color: grey, spacing: 2)
    p.rule(114, rose, 1)
    p.text("Lena Hartwig Versicherungsmaklerin", left, 148)
    p.text("Lindenhof 4, 50667 Köln", left, 164)
    p.text("Garmisch, 2. Dezember 2026", right, 148, color: grey, toRight: true)
    p.text("Provisionsabrechnung", left, 218, size: 20, color: rose)
    p.text("Guten Tag Frau Hartwig, hier ist Ihre Abrechnung für den vergangenen Monat.", left, 246)
    p.fill(left, 266, right - left, 108, color(0xFAF3F4))
    let facts = [("Versicherer:", "Alpenrose"), ("Abrechnungsnr.:", "COM-1102"), ("Zeitraum:", "01.11.2026 - 30.11.2026"),
                 ("Provisionsbetrag:", "860,50 EUR")]
    for (i, f) in facts.enumerated() {
        p.text(f.0, left + 16, 290 + CGFloat(i) * 22, size: 11, color: grey)
        p.text(f.1, left + 150, 290 + CGFloat(i) * 22, size: 11, bold: i == 3)
    }
    p.table(412, ["Vertrag", "Kunde", "Sparte", "Beitrag", "Anteil"],
            [["AR 7-3310", "Ida Brandner", "Hausrat", "3.105,00 €", "310,50 €"],
             ["AR 7-3318", "Tischlerei Veit", "Haftpflicht", "2.900,00 €", "290,00 €"],
             ["AR 7-3325", "Noah Lechner", "Wohngebäude", "2.600,00 €", "260,00 €"]],
            total: ["Summe", "", "", "8.605,00 €", "860,50 €"], accent: rose)
    p.text("Der Betrag wird in den nächsten Tagen überwiesen.", left, 566)
    p.text("Ihre Alpenrose Maklerbetreuung", left, 590)
    p.footer(["Alpenrose ist ein erfundener Versicherer. Dieses Dokument hat keine rechtliche Bedeutung."])
    p.save()
}

func hafenblick() {
    let p = Page("Hafenblick.pdf", family: "Avenir Next"), teal = color(0x0F6B6B)
    p.fill(0, 0, 595, 104, teal)
    p.text("HAFENBLICK", left, 56, size: 20, bold: true, color: .white, spacing: 3)
    p.text("Partner office Bremen", left, 76, size: 9.5, color: NSColor(white: 1, alpha: 0.8))
    p.text("Broker commission statement", right, 62, size: 12, bold: true, color: .white, toRight: true)
    p.text("For Lena Hartwig, Lindenhof 4, 50667 Köln", left, 142, color: grey)
    let facts = [("Commission due", "EUR 2,315.00"), ("Month", "11/2026"), ("Reference", "COM-1103"), ("Carrier", "Hafenblick")]
    for (i, f) in facts.enumerated() {
        let y = 182 + CGFloat(i) * 27
        p.text(f.0, left, y, size: 11.5, color: grey)
        p.text(f.1, 300, y, size: 11.5, bold: i == 0)
        p.rule(y + 9)
    }
    p.text("How it adds up", left, 326, size: 13, bold: true, color: teal)
    p.table(354, ["Contract", "Client", "Line", "Premium", "Share 12.5%"],
            [["HB/88120", "Reederei Tamm", "Cargo", "7,360.00", "920.00"],
             ["HB/88134", "Lotte Janssen", "Boat", "6,520.00", "815.00"],
             ["HB/88151", "Kontor Siebeck", "Contents", "4,640.00", "580.00"]],
            total: ["Sum", "", "", "18,520.00", "2,315.00"], accent: teal)
    p.text("All figures in euros. Payment follows on the fifth working day.", left, 508)
    p.footer(["Hafenblick is a made-up insurer. This document has no legal meaning."])
    p.save()
}

func meridian() {
    let p = Page("Meridian.pdf", family: "Helvetica Neue"), plum = color(0x4B3B78)
    p.text("meridian", left, 74, size: 25, bold: true, color: plum)
    p.circle(left + 111, 67, 7, color(0xE0A030))
    p.text("Commission statement", right, 70, size: 13, color: plum, toRight: true)
    p.text("Lena Hartwig Insurance Broker", left, 122)
    p.text("Lindenhof 4, 50667 Köln", left, 137)
    p.fill(left, 168, right - left, 72, color(0xF1EFF7))
    let facts = [("Statement no.", "COM-1104"), ("Insurer", "Meridian"), ("Period", "2026-11"), ("Commission", "€ 640.00")]
    for (i, f) in facts.enumerated() {
        let x = left + 18 + CGFloat(i) * 115
        p.text(f.0, x, 194, size: 9, color: grey)
        p.text(f.1, x, 216, size: 14, bold: true, color: plum)
    }
    p.text("Your contracts", left, 284, size: 13, bold: true)
    p.table(312, ["Contract", "Name", "Cover", "Premium", "Your 8%"],
            [["M-5502-A", "Selma Okur", "Legal protection", "3,125.00", "250.00"],
             ["M-5517-C", "Atelier Nuss", "Electronics", "2,687.50", "215.00"],
             ["M-5520-A", "Emil Farkas", "Accident", "2,187.50", "175.00"]],
            total: ["Together", "", "", "8,000.00", "640.00"], accent: plum)
    p.text("Thank you for working with us.", left, 466)
    p.footer(["Meridian is a made-up insurer. This document has no legal meaning."])
    p.save()
}

struct Bill { let number, supplier, town, date, amount, net, tax: String; let rows: [[String]]; let tint: Int; let family: String }

func invoice(_ b: Bill) {
    let p = Page("invoices/\(b.number).pdf", family: b.family), tint = color(b.tint)
    p.fill(left, 52, 5, 34, tint)
    p.text(b.supplier, left + 16, 68, size: 18, bold: true)
    p.text(b.town, left + 16, 84, size: 9, color: grey)
    p.text("Invoice", right, 72, size: 22, color: tint, toRight: true)
    p.text("Lena Hartwig Insurance Broker", left, 136)
    p.text("Lindenhof 4, 50667 Köln", left, 151)
    for (i, f) in [("Invoice no.:", b.number), ("Supplier:", b.supplier), ("Date:", b.date), ("Amount:", b.amount)].enumerated() {
        p.text(f.0, left, 196 + CGFloat(i) * 20, size: 11, color: grey)
        p.text(f.1, left + 90, 196 + CGFloat(i) * 20, size: 11, bold: i == 3)
    }
    p.table(308, ["Article", "Description", "Quantity", "Each", "Net"], b.rows, total: ["Net", "", "", "", b.net], accent: tint)
    let y = 308 + 31 + CGFloat(b.rows.count) * 25
    p.text("VAT 19%", left, y + 20, size: 10); p.text(b.tax, right, y + 20, size: 10, toRight: true)
    p.text("To pay", left, y + 42, size: 12, bold: true); p.text(b.amount, right, y + 42, size: 12, bold: true, toRight: true)
    p.text("Please pay within 14 days.", left, y + 82)
    p.footer(["\(b.supplier) is a made-up company. This document has no legal meaning."])
    p.save()
}

func partyNotes() {
    let p = Page("Office party notes.pdf", family: "Georgia")
    p.text("Office party, December 18", left, 92, size: 22)
    p.text("Notes from Tuesday", left, 114, color: grey)
    let lines = ["We meet at seven in the kitchen on the second floor.", "",
                 "Food: Tom brings soup, Aylin makes two cakes.", "Music: Ben has a playlist and the small speaker.",
                 "Budget: what is left of the commission from the summer fair.", "Presents: one each, not more than ten euros.", "",
                 "The commission for the poster goes to Mira's sister. She sends a sketch on Friday.", "",
                 "Still open: who takes the plants home over the holidays?"]
    for (i, line) in lines.enumerated() { p.text(line, left, 156 + CGFloat(i) * 21, size: 12) }
    p.footer(["Made-up notes."])
    p.save()
}

try FileManager.default.createDirectory(at: folder.appendingPathComponent("invoices"), withIntermediateDirectories: true)
nordlicht(); alpenrose(); hafenblick(); meridian(); partyNotes()
invoice(Bill(number: "INV-301", supplier: "Papierhaus Quendel", town: "Office supplies, Bonn", date: "3 November 2026",
             amount: "€142.80", net: "€120.00", tax: "€22.80",
             rows: [["P-110", "Copy paper, box", "4", "€18.50", "€74.00"], ["P-204", "Folders, blue", "20", "€2.30", "€46.00"]],
             tint: 0x3B6FB5, family: "Helvetica Neue"))
invoice(Bill(number: "INV-302", supplier: "Studio Farnkraut", town: "Print and signs, Aachen", date: "17.11.2026",
             amount: "€416.50", net: "€350.00", tax: "€66.50",
             rows: [["S-01", "Window lettering", "1", "€230.00", "€230.00"], ["S-07", "Business cards", "300", "€0.40", "€120.00"]],
             tint: 0x4C8C4A, family: "Avenir Next"))
