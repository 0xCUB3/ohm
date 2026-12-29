import CoreGraphics
import Foundation

/// Where a picture of a page has to be covered so it shows no card number, security code or password. A frame of
/// another site can't be looked into, so on a page that takes a card it is covered whole.
public struct SecretFieldCover: Decodable, Equatable, Sendable {
    // MARK: - Types

    /// Who a picture is for, which decides whether the fields a person signs in with show as the page draws them.
    public struct Audience: Sendable {
        /// Agents, thumbnails and shared screens, which see no secret at all.
        public static let anyone = Audience(signsIn: false)
        /// The person signing in to the page themselves. A password stays the dots the page draws, and a one-time code
        /// shows, while card numbers, security codes and payment frames stay covered.
        public static let personSigningIn = Audience(signsIn: true)

        /// Reads the viewport's size and the secrets in it, as `[x, y, width, height]` in CSS pixels.
        public let script: String

        private init(signsIn: Bool) {
            script = "(() => {\nconst signsIn = \(signsIn);\n" + SecretFieldCover.body
        }
    }

    // MARK: - Static Variables

    /// The script for a picture anyone may see.
    public static var script: String { Audience.anyone.script }

    private static let body = """
        const number = /cc-?number|card.?(number|num|no\\b|[1-4]\\b)|\\bpan\\b|kartennummer|num[eé]ro de (la )?carte|n[uú]mero de (la )?tarjeta/i;
        const code = /cc-?csc|cvv|cvc|\\bcsc\\b|\\bcid\\b|security.?code|card.?code|verification.?(value|code)|pr[uü]fnummer/i;
        const secret = /(?:current|new)-password|password|passcode|passphrase|\\b(?:passwd|pwd)\\b/i;
        const provider = /stripe|braintree|adyen|checkout|paypal|square|worldpay|cybersource|authorize\\.net|spreedly|recurly|mollie|klarna|hosted.?field|payment|card/i;
        const boxes = [];
        const names = (el) => ['autocomplete', 'name', 'id', 'placeholder', 'aria-label', 'title', 'data-testid']
        .map((key) => el.getAttribute(key) || '').join(' ') + ' '
        + Array.from(el.labels || []).map((label) => label.textContent).join(' ');
        const isCard = (text) => (text.match(/\\d[\\d \\-\\u00a0]{11,22}\\d/g) || []).some((run) => {
        const digits = run.replace(/\\D/g, '');
        if (digits.length < 13 || digits.length > 19 || /^0+$/.test(digits)) return false;
        let sum = 0;
        for (let i = 0; i < digits.length; i++) {
        let digit = +digits[digits.length - 1 - i];
        if (i % 2 && (digit *= 2) > 9) digit -= 9;
        sum += digit;
        }
        return sum % 10 === 0;
        });
        const add = (rect, at) => {
        if (rect.width > 1 && rect.height > 1) boxes.push([rect.x + at.x, rect.y + at.y, rect.width, rect.height]);
        };
        const takesCard = (doc) => /card number|credit card|debit card|security code|cvv|cvc|payment|checkout/i
        .test((doc.body?.innerText || '').slice(0, 60000) + ' ' + doc.location.href);
        const read = (root, doc, at) => {
        for (const el of root.querySelectorAll('input, textarea, select')) {
        if (el.type === 'hidden' || !el.value) continue;
        if (signsIn && /one-time-code/.test(el.autocomplete) && !isCard(el.value)) continue;
        const isSecret = el.type === 'password' || secret.test(names(el));
        if ((isSecret && (!signsIn || el.type !== 'password')) || number.test(names(el)) || code.test(names(el)) || isCard(el.value)) {
        add(el.getBoundingClientRect(), at);
        }
        }
        for (const el of root.querySelectorAll('iframe, frame, object, embed')) {
        const rect = el.getBoundingClientRect();
        let inner = null;
        try { inner = el.contentDocument; } catch {}
        if (inner?.body) {
        read(inner, inner, { x: at.x + rect.x + el.clientLeft, y: at.y + rect.y + el.clientTop });
        } else if (provider.test((el.src || '') + ' ' + names(el)) || takesCard(doc)) {
        add(rect, at);
        }
        }
        for (const el of root.querySelectorAll('*')) {
        if (el.shadowRoot) read(el.shadowRoot, doc, at);
        else if (el.localName.includes('-') && (number.test(el.localName + ' ' + names(el))
        || code.test(el.localName + ' ' + names(el)))) add(el.getBoundingClientRect(), at);
        }
        const texts = doc.createTreeWalker(root === doc ? doc.body || doc : root, NodeFilter.SHOW_TEXT);
        for (let node = texts.nextNode(); node; node = texts.nextNode()) {
        if (!/\\d{4}/.test(node.data)) continue;
        if (isCard(node.data)) {
        const range = doc.createRange();
        range.selectNodeContents(node);
        for (const rect of range.getClientRects()) add(rect, at);
        continue;
        }
        for (let el = node.parentElement, up = 0; el && up < 3 && el.textContent.length <= 60;
        el = el.parentElement, up++) {
        if (isCard(el.textContent)) { add(el.getBoundingClientRect(), at); break; }
        }
        }
        };
        read(document, document, { x: 0, y: 0 });
        const view = window.visualViewport;
        const scale = view?.scale || 1;
        const seen = ([x, y, w, h]) => [
        (x - (view?.offsetLeft || 0)) * scale, (y - (view?.offsetTop || 0)) * scale, w * scale, h * scale];
        return JSON.stringify({ width: innerWidth, height: innerHeight, boxes: boxes.map(seen) });
        })()
        """

    // MARK: - Variables

    public let width: Double
    public let height: Double
    public let boxes: [[Double]]

    // MARK: - Initializers

    /// The answer of `script`, or nil when the page gave none that can be trusted.
    public init?(answer: String?) {
        guard let data = answer?.data(using: .utf8), let cover = try? JSONDecoder().decode(Self.self, from: data),
            cover.width > 0, cover.height > 0,
            cover.boxes.allSatisfy({ $0.count == 4 && $0.allSatisfy(\.isFinite) })
        else { return nil }
        self = cover
    }

    // MARK: - Covering

    /// The same places from the document's top left, on a page scrolled by `scroll`.
    public func boxes(scrolledBy scroll: CGPoint) -> [CGRect] {
        boxes.map {
            CGRect(x: $0[0] + scroll.x, y: $0[1] + scroll.y, width: $0[2], height: $0[3]).insetBy(dx: -2, dy: -2)
        }
    }

    /// What to paint over in a picture of the page `size` large, measured from its top left. A picture taller than the
    /// page's own viewport shows the page behind a toolbar, so each cover reaches as far as the page may have moved.
    public func covers(in size: CGSize) -> [CGRect] {
        let scale = size.width / width
        let moved = max(0, size.height - height * scale)
        return boxes.map { box in
            CGRect(
                x: box[0] * scale, y: box[1] * scale, width: box[2] * scale, height: box[3] * scale + moved
            )
            .insetBy(dx: -2, dy: -2)
        }
        .filter { $0.intersects(CGRect(origin: .zero, size: size)) }
    }
}
