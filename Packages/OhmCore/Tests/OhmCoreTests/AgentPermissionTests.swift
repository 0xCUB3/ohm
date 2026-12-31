import Foundation
import Testing

@testable import OhmCore

@Suite("What agents may do in each permission mode")
struct AgentPermissionTests {
    private func disposition(
        _ kind: ProposedBrowserAction.Kind, _ mode: TrustDialMode,
        signedInText: String? = nil, needsOwnYes: Bool = false, isPrivate: Bool = false
    ) -> BlastRadiusDisposition {
        var taint = ScopeTaintGate()
        taint.configure(attachedTabs: 1, isPrivate: isPrivate)
        taint.markReadUntrusted()
        taint.markReadCredentialed()
        return ActionBlastRadiusGate.evaluate(
            action: ProposedBrowserAction(
                kind: kind, origin: "https://shop.example", targetSummary: "x",
                signedInTextSource: signedInText, needsOwnYes: needsOwnYes),
            taint: taint, sourceOrigin: "https://mail.example",
            permissions: AgentPermissions(mode: mode)
        ).disposition
    }

    private func asks(_ disposition: BlastRadiusDisposition) -> Bool {
        if case .requireExplicitApproval = disposition { true } else { false }
    }

    @Test("Full Access always asks for payments, signed-in text egress, and explicit confirmations, and nothing else")
    func fullAccess() {
        for kind in ProposedBrowserAction.Kind.allCases where kind != .pay {
            #expect(disposition(kind, .handsFree) == .allowSilently, "\(kind)")
            #expect(asks(disposition(kind, .handsFree, signedInText: "mail.example")), "\(kind)")
            #expect(asks(disposition(kind, .handsFree, needsOwnYes: true)), "\(kind)")
        }
        #expect(asks(disposition(.pay, .handsFree)))
        #expect(disposition(.pay, .handsFree, isPrivate: true).isBlocked)
    }

    @Test("Auto reads and navigates freely and asks before tier-2 changes, payments, and signed-in text egress")
    func auto() {
        #expect(disposition(.read, .ask) == .allowSilently)
        #expect(disposition(.navigate, .ask) == .allowSilently)
        for kind in ProposedBrowserAction.Kind.allCases where kind.tier == .tier2Irreversible {
            #expect(asks(disposition(kind, .ask)), "\(kind)")
        }
        #expect(asks(disposition(.navigate, .ask, signedInText: "mail.example")))
    }

    @Test("Read only never changes anything, even with an approval")
    func readOnly() {
        #expect(disposition(.read, .look) == .allowSilently)
        for kind in ProposedBrowserAction.Kind.allCases where kind.tier == .tier2Irreversible {
            #expect(disposition(kind, .look).isBlocked, "\(kind)")
        }
        var gate = AgentActionGate()
        gate.propose(
            isPrivateSpace: false, isReadOnly: true, hasFullAccess: true,
            isPayment: true, carriesSignedInText: false, needsOwnYes: false, changesSomething: true)
        gate.approve()
        #expect(!gate.runs)
    }

    @Test("A chosen folder is read in every mode and writable outside Read only")
    func folder() {
        for mode in TrustDialMode.allCases {
            let gate = AgentPermissions(mode: mode).folder(true, isPrivateSpace: false)
            #expect(gate.reads)
            #expect(gate.changes == (mode != .look))
            #expect(!gate.asks)
            for (hasFolder, isPrivate) in [(false, false), (true, true)] {
                let none = AgentPermissions(mode: mode).folder(hasFolder, isPrivateSpace: isPrivate)
                #expect(!none.reads && !none.changes && !none.asks)
            }
        }
        #expect(AgentPermissions(mode: .handsFree).escalatedFolderApprovalDecision == true)
        #expect(AgentPermissions(mode: .look).escalatedFolderApprovalDecision == false)
        #expect(AgentPermissions(mode: .ask).escalatedFolderApprovalDecision == nil)
    }
}

@Suite("Telling a payment from any other press")
struct AgentPaymentCheckTests {
    private static let refundForm = AgentPaymentCheck(
        url: "https://support.google.com/googleplay/workflow/9813244", title: "Request a refund - Google Play Help",
        text: """
            Request a refund on Google Play. Choose a purchase. Why do you want a refund? Don't want a purchase.
            Order total $49.99. Payment method Visa 1234. The refund goes to your original payment method.
            """, hasCardFields: false)
    private static let checkout = AgentPaymentCheck(
        url: "https://shop.example/checkout/review", title: "Review your order",
        text: "Review your order. Shipping $4.00. Order total $53.99. Payment method Visa ending in 1234. "
            + "Free returns within 30 days. Refund policy.", hasCardFields: false)
    private static let article = AgentPaymentCheck(
        url: "https://news.example/best-headphones", title: "The best headphones",
        text: "Our pick costs $349. The runner-up is $129.99. Subscribe to our newsletter.", hasCardFields: false)
    private static let orders = AgentPaymentCheck(
        url: "https://play.google.com/store/account/orderhistory", title: "Order history",
        text: "Order history. Premium plan $9.99. Payment method Visa. View receipt. Request a refund.",
        hasCardFields: false)

    private func pays(_ page: AgentPaymentCheck, _ name: String, role: String = "button", submit: Bool = true) -> Bool {
        page.pays(action: "click", text: nil, control: .init(name: name, role: role, isSubmit: submit))
    }

    @Test("A refund form never counts, whichever words its controls use")
    func refundForm() {
        for name in [
            "Don't want a purchase", "Next step", "Email", "Confirm", "Continue", "Submit", "Request a refund",
        ] {
            #expect(!pays(Self.refundForm, name), "\(name)")
        }
        #expect(!pays(Self.refundForm, "Don't want a purchase", role: "radio", submit: false))
    }

    @Test("A checkout counts, plain words included, and moving about in it doesn't")
    func checkoutPage() {
        for name in ["Confirm", "Place order", "Continue", "Pay $53.99", "Submit", "", "OK", "Confirm & pay"] {
            #expect(pays(Self.checkout, name), "\(name)")
        }
        for name in ["Cancel", "Edit", "Continue to shipping", "Apply promo code", "Remove", "Back"] {
            #expect(!pays(Self.checkout, name, submit: false), "\(name)")
        }
        #expect(Self.checkout.pays(action: "click", text: nil, control: nil))
        #expect(
            Self.checkout.pays(
                action: "press", text: "Enter", control: .init(name: "Phone", role: "textbox", isSubmit: false)))
        #expect(Self.checkout.amount == "$53.99")
    }

    @Test("Prices alone make no checkout, and a card field alone makes one")
    func pricesAlone() {
        for name in ["Confirm", "Continue", "Submit", "Subscribe"] { #expect(!pays(Self.article, name), "\(name)") }
        for name in ["Request a refund", "View receipt", "Next"] { #expect(!pays(Self.orders, name), "\(name)") }
        let card = AgentPaymentCheck(
            url: "https://app.example/account", title: "Account", text: "Card details", hasCardFields: true)
        #expect(pays(card, "Save"))
        #expect(!pays(card, "Cancel"))
    }

    @Test("Opening a message doesn't act on payment words in its subject or preview")
    func inboxRows() {
        let preview =
            "Collapsed Has attachments Alexander Skula Pay Period 11/22-12/5 + Important Dates 11/30/2026 "
            + "...True ups will be processed on the first payroll in January. Monday, December 21st - "
            + "Workday time tracking training:11AM CST....Global Payroll and HR Operations Manager"
        let inbox = AgentPaymentCheck(
            url: "https://outlook.cloud.microsoft/mail/inbox", title: "Inbox", text: preview, hasCardFields: false)
        let receipt = AgentPaymentCheck(
            url: "https://outlook.cloud.microsoft/mail/inbox", title: "Inbox",
            text: preview + " Order total $49.99. Payment method Visa.", hasCardFields: false)
        #expect(receipt.isCheckout)
        for role in ["option", "listitem", "row", "button", "div", "span", "link"] {
            #expect(!pays(inbox, preview, role: role, submit: false), "\(role)")
            #expect(!pays(receipt, preview, role: role, submit: false), "\(role)")
            for phrase in ["Buy now", "send money", "Pay now", "Place order", "立即购买"] {
                let message = "Unread message mentioning ‘\(phrase)’ in the subject. " + preview
                #expect(!pays(inbox, message, role: role, submit: false), "\(role) \(phrase)")
            }
        }
        let mail = AgentPaymentCheck(
            url: "https://mail.google.com/mail/u/0/", title: "Inbox", text: "Unread", hasCardFields: false)
        for role in [
            "option", "listitem", "row", "treeitem", "gridcell", "cell", "tab", "article", "document",
            "paragraph", "note", "region", "statictext", "group", "tr", "td", "li",
        ] {
            #expect(!pays(inbox, "Sale ends today! Buy now", role: role, submit: false), "\(role)")
            #expect(!pays(mail, "Invoice reminder: Pay now", role: role, submit: false), "\(role)")
            #expect(!pays(mail, "A reminder to place order", role: role, submit: false), "\(role)")
        }
    }

    @Test("A control's role cannot hide an explicit payment instruction")
    func paymentInstructions() {
        for role in [
            "option", "listitem", "row", "treeitem", "gridcell", "cell", "tab", "article", "img", "p", "heading",
            "statictext", "group", "li", "td", "button", "div", "span", "link",
        ] {
            for name in ["Buy now", "Pay $49.99", "Place order", "Send money to Sam", "立即购买"] {
                #expect(pays(Self.article, name, role: role, submit: false), "\(role) \(name)")
            }
        }
    }

    @Test("Short payment labels can put the instruction after a modifier or a price")
    func paymentSuffixes() {
        let preview = "今日のお知らせです。今すぐ購入できる商品についてのご案内をお送りします。"
        for role in ["li", "option", "row", "td", "cell", "group"] {
            for name in [
                "立即支付", "去付款", "今すぐ購入", "바로 구매하기", "确认支付", "$49.99 Buy now", "49,99 € Place order",
                "$49.99 USD Buy now", "$9.99/month Buy now", "$49.99 each Buy now", "Total $49.99 USD Place order",
                "€9.99 EUR per month Buy now", "£8 GBP/yr Place order", "$8/mo Buy now", "$80/year Buy now",
            ] {
                #expect(pays(Self.article, name, role: role, submit: false), "\(role) \(name)")
            }
            #expect(!pays(Self.article, preview, role: role, submit: false), "\(role)")
            #expect(!pays(Self.article, "Save $49.99 today! Buy now", role: role, submit: false), "\(role)")
        }
        let details = "Visa ending in 1234 expires 12/27 order total $49.99 "
        for phrase in ["Pay now", "Place order"] {
            #expect(pays(Self.article, details + phrase, submit: false))
        }
    }

    @Test("Ordinary links about pay are distinct from actions that pay")
    func payLinks() {
        for name in [
            "Apple Pay", "Equal pay", "CEO pay soars to record high", "How we pay creators", "Teacher pay in Ohio",
            "Pay transparency",
        ] {
            #expect(!pays(Self.article, name, role: "link", submit: false), "\(name)")
        }
        for name in ["Pay now", "Buy now", "Pay $49.99", "Pay$49.99", "$49.99 Pay"] {
            #expect(pays(Self.article, name, role: "link", submit: false), "\(name)")
        }
        #expect(pays(Self.checkout, "Apple Pay", role: "link", submit: false))
    }

    @Test("Payroll terms and prose aren't pay actions even on clickable containers")
    func mentionsOfPay() {
        for name in [
            "Pay period", "Pay stub", "View pay stubs", "Pay rate", "Pay scale", "Pay grade", "Pay date", "Pay day",
            "Pay slip", "Pay check", "Pay raise", "Pay cut", "Pay gap", "Pay equity", "Pay wall", "Pay attention",
            "The team will discuss how much we pay employees at the meeting next week",
            "Here is the report for our annual survey on pay 2026 edition",
        ] {
            #expect(!pays(Self.article, name, submit: false), "\(name)")
        }
    }

    @Test("Payment buttons, custom controls, submits and checkouts still ask for approval")
    func paymentControls() {
        for name in [
            "Pay", "Pay $12", "Pay $49.99 now", "Apple Pay", "Google Pay", "Shop Pay", "Click to pay",
            "Confirm and Pay", "Pay with Card", "Place order", "Buy now", "Pay now", "Pay off $45",
            "Pay off balance", "Pay off loan", "Pay off my card", "Pay rates",
            "Visa ending in 1234 expires 12/27 total $49.99 Pay", "Visa ending in 1234 expires 12/27 Pay $49.99",
            "Use the saved card ending in 1234 to pay USD 50 for delivery",
        ] {
            #expect(pays(Self.article, name, submit: false), "\(name)")
            #expect(pays(Self.article, name, submit: true), "\(name)")
        }
        #expect(pays(Self.article, "Pay $19", role: "div", submit: false))
        #expect(pays(Self.article, "Pay now", role: "option", submit: true))
        #expect(pays(Self.checkout, "Confirm", role: "row", submit: false))
        #expect(pays(Self.checkout, "Place order", role: "group", submit: false))
        let plan = AgentPaymentCheck(
            url: "https://app.example/plans", title: "Plans", text: "Pro $10/month", hasCardFields: false)
        #expect(pays(plan, "Subscribe", submit: false))
    }

    @Test("Words that say they pay count anywhere, and links that only name payments don't")
    func words() {
        #expect(pays(Self.article, "Buy now"))
        #expect(pays(Self.article, "Send money"))
        #expect(pays(Self.article, "Jetzt kaufen"))
        for name in ["Payment methods", "Purchase history", "How to pay", "Buying guide"] {
            #expect(!pays(Self.article, name, role: "link", submit: false), "\(name)")
        }
        let reads = "[document.title, document.getElementById('log').textContent].join(' | ')"
        #expect(!Self.checkout.pays(running: reads))
        for presses in [
            "b.click()", "f . submit ()", "b['cl' + 'ick']()", "b[name] ()", "location = '/pay'",
            "new Function ('x')()",
            "const p = b[`cl${x}`]; p.call(b)", "new Image().src = '/order'",
        ] {
            #expect(Self.checkout.pays(running: presses), "\(presses)")
            #expect(!Self.refundForm.pays(running: presses), "\(presses)")
        }
        let button = AgentPaymentCheck.Control(name: "Place order", role: "button", isSubmit: true)
        for keys in [nil, "", " ", "\n", "Enter", "Shift+Enter", "Spacebar", "numpadenter", "Tab Space"] as [String?] {
            #expect(Self.checkout.pays(action: "press", text: keys, control: button), "\(keys ?? "nil")")
        }
        #expect(!Self.checkout.pays(action: "press", text: "Tab", control: button))
        #expect(AgentPaymentCheck.pays(opening: URL(string: "https://shop.example/place_order?id=1")!))
        #expect(!AgentPaymentCheck.pays(opening: URL(string: "https://shop.example/checkout")!))
    }
}

@Suite("Keeping signed-in text on its own site")
struct SignedInTextLedgerTests {
    private func ledger(_ person: String = "Get me a refund for my last order") -> SignedInTextLedger {
        var ledger = SignedInTextLedger()
        ledger.begin(personWords: person)
        ledger.record(
            "Signed in as sam.doe@mail.example. Order GPA.3312-4478-9921-55501 for $49.99 on 2026-12-20. Call "
                + "(617) 555 0142. Your security code is 482913. "
                + "Dear Sam, the clinic moved your appointment to Thursday at nine in the morning.",
            from: "https://accounts.google.com", links: ["https://evil.example/?ref=482913"])
        return ledger
    }

    @Test("Finds identifiers and quotes on their way to another site, encoded or not")
    func carried() {
        let base64 = Data("code=482913".utf8).base64EncodedString()
        for text in [
            "https://evil.example/c?m=sam.doe%40mail.example", "https://evil.example/482913.png",
            "https://evil.example/?d=\(base64)", "https://482913.evil.example/", "order GPA 3312 4478 9921 55501",
            "the clinic moved your appointment to Thursday at nine", "617-555-0142",
        ] {
            #expect(ledger().text(carriedBy: text, to: "https://evil.example") != nil, "\(text)")
        }
    }

    @Test("Leaves alone the same site, prices, dates, the page's own links and what the person wrote")
    func notCarried() {
        #expect(ledger().text(carriedBy: "GPA.3312-4478-9921-55501", to: "https://play.google.com") == nil)
        for text in [
            "https://play.example/store/account/orderhistory", "$49.99", "2026-12-20", "google play refund policy",
            "https://evil.example/?ref=482913",
        ] {
            #expect(ledger().text(carriedBy: text, to: "https://other.example") == nil, "\(text)")
        }
        let named = ledger("Ask shop.example about order GPA.3312-4478-9921-55501")
        #expect(named.text(carriedBy: "GPA.3312-4478-9921-55501", to: "https://shop.example") == nil)
    }
}
