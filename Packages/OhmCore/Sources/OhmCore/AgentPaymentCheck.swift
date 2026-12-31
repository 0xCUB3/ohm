import Foundation

/// Whether an agent's action in a page would pay: buy, subscribe, renew, send money, confirm an order or change how the
/// person pays. The words on a control decide when they say so themselves; a control that says only "Confirm" or
/// "Continue" counts when the page around it is a checkout. A page that merely mentions prices isn't one, and a refund,
/// a return or a cancellation isn't a payment.
public struct AgentPaymentCheck: Sendable {
    // MARK: - Types

    /// The control an action works on, as the page names it.
    public struct Control: Sendable {
        // MARK: - Static Variables

        /// PageProbe uses the tag name when there's no explicit role.
        private static let contentRoles: Set<String> = [
            "option", "listitem", "row", "treeitem", "gridcell", "cell", "tab", "radio", "article", "document",
            "paragraph", "note", "region", "statictext", "group", "list", "outline", "table", "li", "tr", "td", "th",
        ]
        private static let nonPaymentWordsAfterPay: Set<String> = [
            "period", "periods", "stub", "stubs", "rate", "scale", "scales", "grade", "grades", "date", "dates",
            "day", "days", "slip", "slips", "check", "checks", "raise", "raises", "cut", "cuts", "gap", "gaps",
            "equity", "wall", "walls", "attention", "transparency",
        ]

        // MARK: - Variables

        public let name: String
        public let role: String
        public let isSubmit: Bool
        fileprivate let words: [String]

        /// Message rows can quote a button. A long preview can also be exposed as a button or link.
        /// Selector results truncate names at 80 characters. Submits include confirmation dialogs,
        /// whose entire question matters.
        public var mayQuoteActions: Bool {
            !isSubmit && (Self.contentRoles.contains(role.lowercased()) || words.count > 12 || name.count >= 80)
        }

        // MARK: - Initializers

        public init(name: String, role: String, isSubmit: Bool) {
            self.name = name
            self.role = role
            self.isSubmit = isSubmit
            words = AgentPaymentCheck.words(name)
        }

        // MARK: - Checking Actions

        /// Pay can start an instruction, end a wallet name or follow card details. Payroll terms remain
        /// descriptive even when the page also shows a receipt.
        public func namesPayAction(onCheckout: Bool) -> Bool {
            guard words.contains("pay") else { return false }
            let acceptsMention = onCheckout || isSubmit || (!mayQuoteActions && words.count <= 8)
            return words.indices.contains { index in
                guard words[index] == "pay", index == 0 || index == words.count - 1 || acceptsMention else {
                    return false
                }
                let next = words.dropFirst(index + 1).first ?? ""
                return !Self.nonPaymentWordsAfterPay.contains(next)
            }
        }

        /// Card details can precede the price. Only the payment instruction may follow it.
        fileprivate var endsInPricedAction: Bool {
            let range = NSRange(name.startIndex..., in: name)
            guard let price = actionPriceRx.matches(in: name, range: range).last,
                let end = Range(price.range, in: name)?.upperBound
            else { return false }
            let action = AgentPaymentCheck.words(String(name[end...])).joined(separator: " ")
            return action == "pay" || payingPhrases.contains(action) || payingPhrasesWithoutSpaces.contains(action)
        }
    }

    // MARK: - Static Variables

    /// Commits money whatever the page around it says.
    private static let payingPhrases = [
        "pay now", "pay with", "pay and", "pay using", "pay for", "pay by", "proceed to pay", "buy now", "buy it now",
        "buy with", "place order", "place your order", "place my order", "submit order", "submit your order",
        "confirm order", "confirm your order", "confirm and pay", "confirm payment", "confirm purchase", "order now",
        "order and pay", "complete order", "complete your order", "complete purchase", "complete payment",
        "complete checkout", "complete booking", "submit payment", "make payment", "make a payment", "purchase now",
        "confirm subscription", "start subscription", "start paid", "subscribe and pay", "renew now",
        "renew subscription",
        "renew membership", "send money", "send payment", "transfer money", "transfer funds", "confirm transfer",
        "wire transfer", "add funds", "add money", "top up", "donate now", "place bid", "confirm bid", "rent now",
        "use this card", "use this payment method", "save card", "add card", "add payment method",
        "save payment method",
        "update payment", "update card", "change payment method", "change card", "book and pay", "reserve and pay",
        // Checkout buttons of shops in other languages.
        "zahlungspflichtig", "jetzt kaufen", "kostenpflichtig", "jetzt bezahlen", "kauf abschließen", "payer",
        "acheter maintenant", "passer la commande", "valider la commande", "pagar", "comprar ahora", "realizar pedido",
        "finalizar compra", "comprar agora", "paga ora", "acquista ora", "nu betalen", "bestelling plaatsen",
        "zapłać", "kup teraz", "betala", "köp nu",
    ]
    private static let payingPhrasesWithoutSpaces = [
        "購入", "注文を確定", "支払", "お支払", "立即购买", "支付", "付款", "提交订单", "立即購買", "구매하기", "결제",
    ]
    /// Commits money when it starts a button's name, but is a plain word in a link such as "Buy online".
    private static let payingVerbs = ["buy", "purchase", "donate", "tip", "checkout with", "kaufen", "bezahlen"]
    /// Starts a paid plan on a page that sells one, and is harmless on a newsletter or a channel.
    private static let subscribingVerbs = [
        "subscribe", "renew", "upgrade", "start trial", "start free trial", "start my free trial", "try free",
        "get started", "join", "get premium", "get pro", "book", "reserve", "rent", "order",
    ]
    /// Says nothing itself, so the page decides.
    private static let plainAnswers = [
        "confirm", "continue", "submit", "ok", "okay", "yes", "agree", "accept", "i agree", "done", "finish",
        "complete",
        "next", "proceed", "place", "verify", "authorize", "approve", "save", "add", "update", "apply", "send", "go",
        "accept and continue", "agree and continue", "agree and confirm", "confirm and continue", "save and continue",
        "submit and continue", "review and confirm", "finalize", "process", "continuer", "confirmer", "valider",
        "weiter", "bestätigen", "bestellen", "confirmar", "continuar", "aceptar", "aceitar", "conferma", "continua",
        "bevestigen", "確定", "確認", "确认", "继续", "확인",
    ]
    /// Moves on within a checkout, changes the cart or steps away, so nothing is paid yet.
    private static let harmlessPhrases = [
        "continue to shipping", "continue to delivery", "continue to payment", "continue to billing",
        "continue to review", "continue to checkout", "proceed to checkout", "go to checkout", "proceed to payment",
        "proceed to shipping", "proceed to delivery", "next shipping", "next delivery", "next payment", "next review",
        "continue shopping", "add to cart", "add to bag", "add to basket", "view cart", "edit cart", "update cart",
        "add promo", "apply promo", "apply coupon", "apply code", "promo code", "gift card balance", "payment history",
        "purchase history", "order history", "payment methods help", "payment options", "how to", "learn more",
        "not now", "no thanks", "maybe later", "sign in", "log in",
    ]
    private static let harmlessNames = ["back", "go back", "edit", "search", "help", "details", "view details", "menu"]
    private static let undoingWords: Set<String> = [
        "refund", "refunds", "return", "returns", "cancel", "canceling", "cancelling", "cancellation", "unsubscribe",
        "dispute", "decline", "remove", "delete", "close", "dismiss",
    ]
    private static let checkoutPathWords: Set<String> = [
        "checkout", "checkouts", "pay", "payment", "payments", "purchase", "buy", "billing", "placeorder",
        "place-order",
        "order-confirm", "confirm-order", "orderreview", "order-review", "review-order", "subscribe", "upgrade",
        "donate",
        "transfer", "sendmoney", "send-money",
    ]
    private static let checkoutHostWords: Set<String> = [
        "checkout", "pay", "payments", "buy", "secure-checkout", "billing",
    ]
    private static let checkoutTextSignals = [
        "order total", "total due", "amount due", "due today", "total to pay", "grand total", "pay with",
        "payment method",
        "payment details", "payment information", "card number", "credit or debit card", "billing address",
        "review your order", "order summary", "will be charged", "you authorize", "place your order", "name on card",
        "security code", "expiration date", "purchase summary", "transfer amount", "sending to", "recipient gets",
        "zahlungsmethode", "gesamtsumme", "zahlungsart", "mode de paiement", "total à payer", "método de pago",
        "total a pagar", "metodo di pagamento", "betaalmethode", "支払い方法", "合計", "付款方式", "결제 수단",
    ]
    private static let paidPlanSignals = [
        "/month", "/mo", "/year", "/yr", "per month", "per year", "a month", "a year", "billed", "renews", "free trial",
        "cancel anytime", "per user", "/week",
    ]
    private static let currencyCodePattern = #"(?:USD|EUR|GBP|CAD|AUD|CHF|JPY|INR|SEK|NOK|DKK|PLN|BRL|MXN)"#
    private static let amountPattern =
        #"(?:[$€£¥₹₩₽₺₫฿]|\b\#(currencyCodePattern)\s?)\s?\d[\d.,]*|\b\d[\d.,]*\s?(?:[€£¥₽₺₫₩]|zł|kr|USD|EUR|GBP|CHF)"#
    private static let amountRx = try! NSRegularExpression(pattern: amountPattern, options: .caseInsensitive)
    // A control may include the currency and billing unit after its price. Page totals still use the amount alone.
    private static let actionPriceRx = try! NSRegularExpression(
        pattern: #"(?:\#(amountPattern))(?:\s*\#(currencyCodePattern)\b)?"#
            + #"(?:\s*(?:each|(?:/\s*|per\s+)(?:month|mo|year|yr|week|day|user))\b)?"#,
        options: .caseInsensitive)
    private static let payAmountRx = try! NSRegularExpression(
        pattern: #"\bpay\b\s*(?:off\s+)?(?:"# + amountPattern + ")", options: .caseInsensitive)
    private static let totalRx = try! NSRegularExpression(
        pattern: #"(?:total|amount due|due today|to pay|you pay|charged)[^\d$€£¥]{0,40}("# + amountPattern + ")",
        options: .caseInsensitive)

    // MARK: - Variables

    private let path: String
    private let host: String
    private let title: String
    private let text: String
    private let hasCardFields: Bool

    // MARK: - Initializers

    /// A page as it is now: its address, its title and headings, the text it shows, and whether it takes a card.
    public init(url: String, title: String, text: String, hasCardFields: Bool) {
        let address = URLComponents(string: url)
        path = (address?.path ?? "").lowercased()
        host = (address?.host ?? "").lowercased()
        self.title = title.lowercased()
        self.text = text.lowercased()
        self.hasCardFields = hasCardFields
    }

    /// What two documents of one page show, each as the JSON of its title, text and card fields, as one.
    public static func joining(_ page: String, _ frame: String) -> String {
        func read(_ json: String) -> [String: Any]? {
            (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
        }
        guard var whole = read(page), let part = read(frame) else { return page }
        whole["text"] = "\(whole["text"] as? String ?? "") \(part["text"] as? String ?? "")"
        whole["hasCardFields"] = whole["hasCardFields"] as? Bool == true || part["hasCardFields"] as? Bool == true
        return (try? JSONSerialization.data(withJSONObject: whole)).map { String(decoding: $0, as: UTF8.self) } ?? page
    }

    // MARK: - Reading the Page

    /// The page takes an order or a payment, going by its card fields, or by its address and text together.
    public var isCheckout: Bool {
        if hasCardFields { return true }
        guard shownAmount != nil else { return false }
        let signals = Self.checkoutTextSignals.count { text.contains($0) }
        return signals >= 2 || (signals >= 1 && namesCheckout) || (namesCheckout && !undoes)
    }

    /// The amount the page asks for: the one beside its total, or the only one it shows.
    public var amount: String? {
        if let match = Self.firstMatch(Self.totalRx, in: text, group: 1) { return match.uppercased() }
        return shownAmount?.uppercased()
    }

    private var shownAmount: String? { Self.firstMatch(Self.amountRx, in: text, group: 0) }

    private var namesCheckout: Bool {
        let parts = path.split { "/._?".contains($0) }.map(String.init)
        return parts.contains { Self.checkoutPathWords.contains($0) }
            || (host.split(separator: ".").first.map { Self.checkoutHostWords.contains(String($0)) } ?? false)
    }

    /// The page is about getting money back or ending something, going by its address and headings.
    private var undoes: Bool {
        !Self.undoingWords.isDisjoint(with: Self.words(path + " " + title))
    }

    // MARK: - Checking Actions

    /// Whether doing `action` with `text` on `control` pays. A control Ohm knows nothing about pays on a checkout.
    public func pays(action: String, text typed: String?, control: Control?) -> Bool {
        switch action {
        case "click", "submit": break
        case "press":
            // A press that names no key counts as a click, so nothing that turns it into one gets past this check.
            if let keys = AgentPressedKeys(typed) {
                guard keys.activates else { return false }
                // What Tab reaches is a control nobody has looked at.
                if keys.activatesAnotherControl { return isCheckout }
            }
        default: return false
        }
        guard let control else { return isCheckout }
        let role = control.role.lowercased()
        // Enter in a field submits its form.
        if ["textbox", "searchbox", "combobox", "spinbutton"].contains(role) {
            return action != "click" && role != "searchbox" && isCheckout && !undoes
        }
        let words = control.words
        let name = words.joined(separator: " ")
        let padded = " \(name) "
        // A preview can quote an instruction. In short CJK labels a modifier often comes
        // before the verb, and an entire sentence can look like a single word.
        let isLink = role == "link"
        let requirePrefix = control.mayQuoteActions && !isCheckout
        let requireCJKPrefix = requirePrefix && name.count > 16
        let hasPhrase = Self.payingPhrases.contains {
            requirePrefix ? padded.hasPrefix(" \($0) ") : padded.contains(" \($0) ")
        }
        if hasPhrase
            || Self.payingPhrasesWithoutSpaces.contains(where: {
                requireCJKPrefix ? name.hasPrefix($0) : name.contains($0)
            })
            || ((requirePrefix || isLink) && control.endsInPricedAction)
        {
            return !Self.undoingWords.contains(words.first ?? "")
        }
        if !Self.undoingWords.isDisjoint(with: words) { return false }
        if Self.harmlessPhrases.contains(where: { padded.contains(" \($0) ") }) { return false }
        if words.contains("pay") {
            if Self.firstMatch(Self.payAmountRx, in: control.name, group: 0) != nil { return true }
            // A link like "Pay invoice" warrants a submit prompt in Ask, but may only open the payment page.
            let checkout = isCheckout
            if !isLink || checkout, control.namesPayAction(onCheckout: checkout) { return true }
        }
        if Self.harmlessNames.contains(where: { name == $0 || name.hasPrefix($0 + " ") }) { return false }
        if Self.payingVerbs.contains(where: { name == $0 || name.hasPrefix($0 + " ") }) {
            return !isLink || isCheckout
        }
        if Self.subscribingVerbs.contains(where: { name == $0 || name.hasPrefix($0 + " ") }) {
            return isCheckout || (!isLink && sellsPlan)
        }
        guard isCheckout, !undoes || hasCardFields else { return false }
        if Self.plainAnswers.contains(name) || name.isEmpty { return true }
        return control.isSubmit || Self.plainAnswers.contains { $0.count > 3 && name.hasPrefix($0 + " ") }
    }

    /// Whether opening `url` alone would confirm an order or a payment.
    public static func pays(opening url: URL) -> Bool {
        let parts = url.path.lowercased().split(separator: "/").map { $0.replacingOccurrences(of: "_", with: "-") }
        return parts.contains {
            [
                "place-order", "placeorder", "confirm-order", "confirm-payment", "complete-purchase", "complete-order",
                "submit-order", "submit-payment", "one-click-buy", "buy-now",
            ].contains($0)
        }
    }

    /// Whether a custom script could press or send something on a page that takes payments. One that only reads doesn't.
    public func pays(running script: String) -> Bool {
        guard isCheckout, !undoes || hasCardFields else { return false }
        let script = script.lowercased().filter { !$0.isWhitespace }
        return [
            "click", "submit", "dispatchevent", "paymentrequest", "fetch", "xmlhttprequest", "sendbeacon", "eval",
            "function(", "import(", "settimeout", "setinterval", "location=", ".href=", "location.assign",
            "location.replace", "open(", "innerhtml", "createelement", ".src=", ".write(", "setattribute", "websocket",
            "worker(",
            // A name put together at run time, as in `el['cl' + 'ick']()`.
            "](", "].call", "].apply", "]?.(", "reflect.", ".call(", ".apply(", ".bind(",
        ]
        .contains { script.contains($0) }
            || script.range(of: #"[\w)\]]\[[^\]]*[+`]"#, options: .regularExpression) != nil
    }

    private var sellsPlan: Bool {
        shownAmount != nil && Self.paidPlanSignals.contains { text.contains($0) }
    }

    // MARK: - Static Utilities

    private static func words(_ text: String) -> [String] {
        text.lowercased().replacingOccurrences(of: "&", with: " and ").split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }

    private static func firstMatch(_ expression: NSRegularExpression, in text: String, group: Int) -> String? {
        guard let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
            let range = Range(match.range(at: group), in: text)
        else { return nil }
        return String(text[range]).trimmingCharacters(
            in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,")))
    }
}
