import Foundation
import Testing

@testable import OhmCore

@Suite("What agents may do in each permission mode")
struct AgentPermissionTests {
    private func disposition(
        _ kind: ProposedBrowserAction.Kind, _ mode: TrustDialMode, questions: FullAccessQuestions = .standard,
        newSite: Bool = false, signedInText: String? = nil, needsOwnYes: Bool = false,
        isPrivate: Bool = false
    ) -> BlastRadiusDisposition {
        var taint = ScopeTaintGate()
        taint.configure(attachedTabs: 1, isPrivate: isPrivate)
        taint.markReadUntrusted()
        taint.markReadCredentialed()
        return ActionBlastRadiusGate.evaluate(
            action: ProposedBrowserAction(
                kind: kind, origin: "https://shop.example", targetSummary: "x", opensNewSite: newSite,
                signedInTextSource: signedInText, needsOwnYes: needsOwnYes),
            taint: taint, sourceOrigin: "https://mail.example",
            permissions: AgentPermissions(mode: mode, questions: questions)
        ).disposition
    }

    private func asks(_ disposition: BlastRadiusDisposition) -> Bool {
        if case .requireExplicitApproval = disposition { true } else { false }
    }

    @Test("Full Access asks for payments, leaving private text and what the mode doesn't cover, and nothing else")
    func fullAccess() {
        for kind in ProposedBrowserAction.Kind.allCases where kind != .pay {
            #expect(disposition(kind, .handsFree, newSite: true) == .allowSilently, "\(kind)")
            #expect(asks(disposition(kind, .handsFree, signedInText: "mail.example")), "\(kind)")
            #expect(asks(disposition(kind, .handsFree, needsOwnYes: true)), "\(kind)")
        }
        #expect(asks(disposition(.pay, .handsFree)))
        #expect(disposition(.pay, .handsFree, questions: .exceptPayments) == .allowSilently)
        #expect(asks(disposition(.pay, .handsFree, questions: .exceptPayments, signedInText: "mail.example")))
        #expect(disposition(.pay, .handsFree, questions: .exceptPayments, isPrivate: true).isBlocked)
    }

    @Test("With every question off, Full Access asks nothing, and the switch means nothing in another mode")
    func noQuestions() {
        for kind in ProposedBrowserAction.Kind.allCases {
            #expect(
                disposition(kind, .handsFree, questions: .none, newSite: true, signedInText: "mail.example")
                    == .allowSilently, "\(kind)")
            #expect(disposition(kind, .handsFree, questions: .none, isPrivate: true).isBlocked, "\(kind)")
            #expect(asks(disposition(kind, .ask, questions: .none, signedInText: "mail.example")), "\(kind)")
        }
        #expect(disposition(.pay, .look, questions: .none).isBlocked)
    }

    @Test("Ask browses freely and asks before changes, payments and new sites, whatever the payments switch says")
    func ask() {
        #expect(disposition(.navigate, .ask) == .allowSilently)
        #expect(asks(disposition(.navigate, .ask, newSite: true)))
        for kind in ProposedBrowserAction.Kind.allCases where kind.tier == .tier2Irreversible {
            #expect(asks(disposition(kind, .ask, questions: .exceptPayments)), "\(kind)")
        }
    }

    @Test("Read only never changes anything, even with an approval")
    func readOnly() {
        #expect(disposition(.read, .look) == .allowSilently)
        for kind in ProposedBrowserAction.Kind.allCases where kind.tier == .tier2Irreversible {
            #expect(disposition(kind, .look, questions: .exceptPayments).isBlocked, "\(kind)")
        }
        var gate = AgentActionGate()
        gate.propose(
            isPrivateSpace: false, isReadOnly: true, hasFullAccess: true, paysWithoutAsking: true, asksNothing: true,
            isPayment: true, carriesSignedInText: false, needsOwnYes: false, opensNewSite: false,
            changesSomething: true)
        gate.approve()
        #expect(!gate.runs)
    }

    @Test("A chosen folder is read in every mode, and changed only as the person said, whom one yes is enough from")
    func folder() {
        for mode in TrustDialMode.allCases {
            for (editsFreely, isAllowed) in [(false, false), (true, false), (false, true), (true, true)] {
                let permissions = AgentPermissions(mode: mode, editsFreely: editsFreely)
                let gate = permissions.folder(true, isPrivateSpace: false, isAllowedInChat: isAllowed)
                let changes = mode == .handsFree || mode == .ask && (editsFreely || isAllowed)
                #expect(gate.reads && gate.changes == changes)
                #expect(gate.asks == (mode == .ask && !changes))
                for (hasFolder, isPrivate) in [(false, false), (true, true)] {
                    let none = permissions.folder(hasFolder, isPrivateSpace: isPrivate, isAllowedInChat: isAllowed)
                    #expect(!none.reads && !none.changes && !none.asks)
                }
            }
        }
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
