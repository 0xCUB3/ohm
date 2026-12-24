import Foundation

/// What a page shows only someone signed in to it: a way to sign out, their account by name, or a private field with
/// something in it. A page that offers to sign in, or only speaks of passwords and accounts, shows none.
public struct SignedInSigns: Sendable {
    // MARK: - Static Variables

    private static let waysOut = [
        "sign out", "signout", "log out", "logout", "sign off", "log off", "logoff", "abmelden", "ausloggen",
        "se déconnecter", "déconnexion", "cerrar sesión", "sair da conta", "terminar sessão", "disconnetti",
        "uitloggen", "logga ut", "wyloguj", "выйти", "ログアウト", "サインアウト", "退出登录", "登出", "로그아웃",
    ]
    private static let waysIn = [
        "sign in", "signin", "log in", "login", "sign up", "create account", "create an account", "register",
        "anmelden", "se connecter", "iniciar sesión", "entrar", "accedi", "inloggen", "ログイン", "登录", "로그인",
    ]
    private static let accounts = [
        "my account", "your account", "account settings", "manage account", "manage your account", "switch account",
    ]
    private static let greetings = ["signed in as ", "logged in as ", "google account "]
    private static let wayOutAddress = #"(?i)(^|[/_?&=.-])(log|sign)[-_]?(out|off)([/_?&=.-]|$)"#

    /// "yes" when a link or form of the page, shown or not, signs out.
    public static let pageQuery = """
        (() => {
          const out = /(^|[\\/_?&=.-])(log|sign)[-_]?(out|off)([\\/_?&=.-]|$)/i;
          return Array.from(document.querySelectorAll('a[href], form[action]')).some((el) =>
            out.test(el.getAttribute('href') || el.getAttribute('action') || '')) ? 'yes' : 'no';
        })()
        """

    // MARK: - Actions

    /// Whether a page that shows `text`, with controls named `controls` that lead to `addresses`, shows any.
    public static func areShown(
        in text: String, controls: [String] = [], addresses: [String] = [], hasFilledSecret: Bool = false
    ) -> Bool {
        // Ohm puts this in place of what it filled in or found hidden there.
        if hasFilledSecret || text.contains("[REDACTED]") { return true }
        if addresses.contains(where: { $0.range(of: wayOutAddress, options: .regularExpression) != nil }) {
            return true
        }
        // A control's name stands alone: a line, a sentence or a quoted name, never words within one.
        let names =
            controls.map(plain)
            + text.split { $0.isNewline || ".|·•\"“”".contains($0) }.filter { $0.count <= 80 }.map { plain(String($0)) }
        func isNamed(_ phrases: [String]) -> Bool {
            names.contains { name in
                phrases.contains { name == $0 || name.hasPrefix($0 + " ") && name.split(separator: " ").count <= 4 }
            }
        }
        if isNamed(waysOut) || names.contains(where: { name in greetings.contains { name.hasPrefix($0) } }) {
            return true
        }
        return isNamed(accounts) && !isNamed(waysIn)
    }

    private static func plain(_ name: String) -> String {
        name.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }
}
