import Foundation

/// The office work Eti knows before anyone starts it. Fictional and general: no real company is in here.
/// Two of them Eti can take over. The others it can only name, which also keeps look-alikes apart.
public enum ProcessLibrary {
    public static let all: [KnownProcess] = [
        commissionStatements, supplierInvoices, deliveryNotes, travelExpenses, purchaseOrders,
        contractRenewals, claims, newHires, paymentReminders, bankStatements,
    ]

    /// More titles of a process. They count as a title only: the word "reminder" inside a text says nothing.
    static let moreTitles = [
        "payment-reminders": ["reminder", "final notice", "second notice", "third notice", "past due notice",
                              "account overdue", "overdue account", "overdue", "Zahlungsaufforderung", "Erinnerung"],
        "delivery-notes": ["Warenbegleitschein", "delivery slip"],
        "new-hires": ["Personalbogen"],
    ]

    /// Labels that tell a commission statement from other papers but are no column of the log.
    static let hints = [
        "commission-statements": [
            "Broker", "Broker name", "Broker no.", "Broker number", "Agent", "Agency", "Agency code", "Agency no.", "Intermediary",
            "Policy", "Policy no.", "Policy number", "Policies", "Policyholder", "Commission rate", "Premium",
            "Vermittler", "Vermittlernummer", "Makler", "Maklernummer", "Partnernummer", "Police", "Policennummer",
            "Vertrag", "Vertragsnummer", "Versicherungsnehmer", "Provisionssatz", "Courtagesatz", "Beitrag",
        ],
    ]

    /// What to compare with when `process` is in question. Work learned from the person is not in `all`: it comes
    /// first, and the sample with the same title makes room for it.
    static func around(_ process: KnownProcess) -> [KnownProcess] {
        guard process.isLearned else { return all }
        let taken = Set(process.documentPhrases.map(KnownProcess.Field.plain))
        return [process] + all.map { sample in
            let phrases = sample.documentPhrases.filter { !taken.contains(KnownProcess.Field.plain($0)) }
            return phrases.count == sample.documentPhrases.count ? sample
                : KnownProcess(id: sample.id, name: sample.name, item: sample.item, items: sample.items,
                               documentPhrases: phrases, tableWords: sample.tableWords, fields: sample.fields,
                               steps: sample.steps, canFinish: sample.canFinish)
        }
    }

    private typealias Field = KnownProcess.Field
    private typealias Step = KnownProcess.Step

    private static let commissionStatements = KnownProcess(
        id: "commission-statements", name: "Log commission statements",
        item: "commission statement", items: "commission statements",
        documentPhrases: ["commission statement", "commission report", "statement of commission", "statement of commissions",
                          "Provisionsabrechnung", "Courtageabrechnung", "Abrechnung Ihrer Provision"],
        tableWords: ["commission", "commissions", "Provision", "Provisionen", "Provisionsliste", "Courtage"],
        fields: [
            Field("Statement", aliases: ["Statement no.", "Statement nr.", "Statement number", "Statement ID", "Statement #",
                                         "Commission statement no.", "Commission statement number",
                                         "Reference", "Reference no.", "Reference number", "Ref.", "Ref. no.",
                                         "Abrechnung", "Abrechnung Nr.", "Abrechnungsnr.", "Abrechnungs-Nr.",
                                         "Abrechnungsnummer", "Referenz", "Referenznummer"], isKey: true),
            Field("Insurer", aliases: ["Insurer name", "Insurance company", "Insurance carrier", "Carrier", "Versicherer",
                                       "Versicherung", "Versicherungsgesellschaft", "Gesellschaft"]),
            Field("Period", aliases: ["Statement period", "Commission period", "Month", "Statement month", "Zeitraum",
                                      "Abrechnungszeitraum", "Monat", "Abrechnungsmonat"]),
            Field("Commission", aliases: ["Commission due", "Commission amount", "Commission total", "Commission payable",
                                          "Commission earned", "Commission (EUR)", "Total commission", "Net commission",
                                          "Provision", "Provision (EUR)", "Provision gesamt", "Provisionsbetrag",
                                          "Gesamtprovision", "Summe Provision", "Courtage", "Courtage gesamt", "Courtagebetrag",
                                          "Auszahlungsbetrag", "Payout", "Payout amount"]),
        ],
        steps: [
            Step(.eti, .readDocuments, "Read the statements"),
            Step(.eti, .fillTable, "Fill the commission log"),
            Step(.eti, .draftMail, "Prepare the mail"),
            Step(.you, .person, "Check and send the mail"),
        ],
        canFinish: true)

    private static let supplierInvoices = KnownProcess(
        id: "supplier-invoices", name: "Log supplier invoices",
        item: "supplier invoice", items: "supplier invoices",
        documentPhrases: ["invoice", "tax invoice", "supplier invoice", "Rechnung", "Eingangsrechnung"],
        tableWords: ["invoice", "invoices", "Rechnung", "Rechnungen", "Rechnungsliste", "Eingangsrechnungen"],
        fields: [
            Field("Invoice", aliases: ["Invoice no.", "Invoice nr.", "Invoice number", "Invoice ID", "Invoice #", "Rechnung",
                                       "Rechnung Nr.", "Rechnungsnr.", "Rechnungs-Nr.", "Rechnungsnummer"], isKey: true),
            Field("Supplier", aliases: ["Supplier name", "Vendor", "Vendor name", "Seller", "Billed by", "Lieferant",
                                        "Verkäufer", "Kreditor", "Rechnungssteller"]),
            Field("Date", aliases: ["Invoice date", "Date of invoice", "Issue date", "Date of issue", "Issued", "Datum",
                                    "Rechnungsdatum", "Ausstellungsdatum"]),
            Field("Amount", aliases: ["Amount due", "Amount (EUR)", "Total", "Total due", "Total amount", "Invoice total",
                                      "Invoice amount", "Grand total", "Gross amount", "Betrag", "Betrag (EUR)",
                                      "Gesamtbetrag", "Gesamtsumme", "Rechnungsbetrag", "Bruttobetrag", "Endbetrag"]),
        ],
        steps: [
            Step(.eti, .readDocuments, "Read the invoices"),
            Step(.eti, .fillTable, "Fill the invoice log"),
            Step(.eti, .draftMail, "Prepare the mail"),
            Step(.you, .person, "Check and send the mail"),
        ],
        canFinish: true)

    private static let deliveryNotes = known(
        "delivery-notes", "Check delivery notes", "delivery note", "delivery notes",
        phrases: ["delivery note", "packing slip", "Lieferschein"], table: ["delivery", "deliveries", "Lieferungen"],
        fields: [
            Field("Delivery note", aliases: ["Delivery note no.", "Delivery note number", "Delivery no.", "Delivery number",
                                             "Lieferschein", "Lieferschein Nr.", "Lieferscheinnr.", "Lieferscheinnummer"], isKey: true),
            Field("Supplier", aliases: ["Vendor", "Sender", "Lieferant", "Absender"]),
            Field("Date", aliases: ["Delivery date", "Date of delivery", "Datum", "Lieferdatum"]),
            Field("Order", aliases: ["Order no.", "Order number", "Purchase order", "PO number", "Bestellnr.", "Bestellnummer"]),
        ],
        steps: ["Compare the note with the order", "Log the delivery", "Report what is missing"])

    private static let travelExpenses = known(
        "travel-expenses", "Process travel expenses", "expense report", "expense reports",
        phrases: ["expense report", "expense claim", "travel expense report", "travel expenses", "Reisekostenabrechnung",
                  "Spesenabrechnung"],
        table: ["expenses", "travel", "Reisekosten", "Spesen"],
        fields: [
            Field("Report", aliases: ["Report no.", "Report number", "Expense report no.", "Trip no.", "Trip number",
                                      "Reisenummer", "Belegnummer"], isKey: true),
            Field("Employee", aliases: ["Employee name", "Traveller", "Traveler", "Mitarbeiter", "Reisender"]),
            Field("Trip", aliases: ["Travel dates", "Destination", "Purpose of trip", "Reiseziel", "Reisezeitraum"]),
            Field("Total", aliases: ["Total expenses", "Amount to reimburse", "Reimbursement", "Gesamt", "Gesamtbetrag",
                                     "Erstattungsbetrag"]),
        ],
        steps: ["Check the receipts", "Enter the expenses", "Approve the payment"])

    private static let purchaseOrders = known(
        "purchase-orders", "Record purchase orders", "purchase order", "purchase orders",
        phrases: ["purchase order", "Bestellung"], table: ["order", "orders", "Bestellungen"],
        fields: [
            Field("Order", aliases: ["Order no.", "Order number", "Purchase order", "Purchase order no.",
                                     "Purchase order number", "PO no.", "PO number", "Bestellung", "Bestellnr.",
                                     "Bestellnummer"], isKey: true),
            Field("Supplier", aliases: ["Vendor", "Lieferant"]),
            Field("Date", aliases: ["Order date", "Datum", "Bestelldatum"]),
            Field("Amount", aliases: ["Total", "Order total", "Total amount", "Betrag", "Gesamtbetrag", "Bestellwert"]),
        ],
        steps: ["Check the order", "Enter it in the order list", "Send the confirmation"])

    private static let contractRenewals = known(
        "contract-renewals", "Track contract renewals", "renewal notice", "renewal notices",
        phrases: ["contract renewal", "renewal notice", "policy renewal", "Vertragsverlängerung"],
        table: ["renewal", "renewals", "contracts", "Verträge"],
        fields: [
            Field("Contract", aliases: ["Contract no.", "Contract number", "Policy no.", "Policy number", "Vertragsnr.",
                                        "Vertragsnummer"], isKey: true),
            Field("Partner", aliases: ["Contract partner", "Customer", "Vertragspartner", "Kunde"]),
            Field("Renewal date", aliases: ["Renews on", "End date", "Verlängerung zum", "Vertragsende"]),
            Field("Term", aliases: ["New term", "Contract term", "Laufzeit"]),
        ],
        steps: ["Check the new terms", "Enter the renewal date", "Ask for approval"])

    private static let claims = known(
        "claims", "Register claims", "claim report", "claim reports",
        phrases: ["claim report", "claim form", "notice of claim", "notice of loss", "Schadenmeldung", "Schadensmeldung",
                  "Schadenanzeige"],
        table: ["claim", "claims", "Schäden"],
        fields: [
            Field("Claim", aliases: ["Claim no.", "Claim number", "Schadennr.", "Schadennummer", "Schadensnummer"], isKey: true),
            Field("Policy", aliases: ["Policy no.", "Policy number", "Versicherungsnummer", "Policennummer"]),
            Field("Date of loss", aliases: ["Loss date", "Date of damage", "Schadendatum", "Schadentag"]),
            Field("Claimant", aliases: ["Policyholder", "Insured", "Versicherungsnehmer", "Anspruchsteller"]),
        ],
        steps: ["Check the policy", "Register the claim", "Confirm it to the customer"])

    private static let newHires = known(
        "new-hires", "Set up new hires", "new hire form", "new hire forms",
        phrases: ["new hire form", "onboarding form", "employment contract", "Arbeitsvertrag", "Personalfragebogen"],
        table: ["employees", "onboarding", "Mitarbeiter", "Personal"],
        fields: [
            Field("Employee", aliases: ["Employee name", "Employee no.", "Employee number", "Mitarbeiter", "Personalnummer"],
                  isKey: true),
            Field("Start date", aliases: ["First day", "Eintrittsdatum", "Beginn"]),
            Field("Position", aliases: ["Job title", "Role", "Stelle"]),
            Field("Department", aliases: ["Team", "Abteilung"]),
        ],
        steps: ["Enter the person", "Order the accounts and the laptop", "Plan the first day"])

    private static let paymentReminders = known(
        "payment-reminders", "Handle payment reminders", "payment reminder", "payment reminders",
        phrases: ["payment reminder", "invoice reminder", "overdue notice", "overdue invoice", "Mahnung",
                  "Zahlungserinnerung"],
        table: ["reminder", "reminders", "overdue", "Mahnungen"],
        fields: [
            Field("Invoice", aliases: ["Invoice no.", "Invoice number", "Rechnung", "Rechnung Nr.", "Rechnungsnr.",
                                       "Rechnungsnummer"], isKey: true),
            Field("Supplier", aliases: ["Vendor", "Creditor", "Lieferant", "Gläubiger"]),
            Field("Due date", aliases: ["Due", "Due since", "Original due date", "New due date", "Fällig am",
                                        "Fälligkeitsdatum", "Fälligkeit", "Zahlbar bis"]),
            Field("Amount", aliases: ["Amount due", "Amount overdue", "Open amount", "Outstanding amount", "Total due",
                                      "Amount outstanding", "Offener Betrag", "Mahnbetrag", "Gesamtforderung", "Gesamtbetrag"]),
        ],
        steps: ["Find the invoice", "Check if it was paid", "Pay it or answer"])

    private static let bankStatements = known(
        "bank-statements", "Match bank statements", "bank statement", "bank statements",
        phrases: ["bank statement", "account statement", "statement of account", "Kontoauszug"],
        table: ["bank", "payments", "Zahlungen"],
        fields: [
            Field("Statement", aliases: ["Statement no.", "Statement number", "Auszug", "Auszug Nr.", "Auszugsnr.", "Auszugsnummer",
                                         "Kontoauszug Nr."], isKey: true),
            Field("Account", aliases: ["Account no.", "Account number", "IBAN", "Konto", "Kontonummer"]),
            Field("Period", aliases: ["Statement period", "Zeitraum"]),
            Field("Balance", aliases: ["Closing balance", "New balance", "Saldo", "Endsaldo", "Neuer Kontostand"]),
        ],
        steps: ["Match the payments", "Mark what is paid", "Look into what is left"])

    /// Work Eti can name but not take over: every step is the person's.
    private static func known(_ id: String, _ name: String, _ item: String, _ items: String, phrases: [String],
                              table: [String], fields: [Field], steps: [String]) -> KnownProcess {
        KnownProcess(id: id, name: name, item: item, items: items, documentPhrases: phrases, tableWords: table,
                     fields: fields, steps: steps.map { Step(.you, .person, $0) }, canFinish: false)
    }
}
