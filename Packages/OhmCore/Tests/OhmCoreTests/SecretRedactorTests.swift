import Foundation
import Testing

@testable import OhmCore

@Suite("Secret redaction before persistence")
struct SecretRedactorTests {
    @Test("Typed passwords never survive, whatever the phrasing")
    func passwordsAreRedacted() {
        let cases: [(String, String)] = [
            ("my sudo password is hunter", "my sudo password is [REDACTED]"),
            ("sudo password: Tr0ub4dor&3 thanks", "sudo password: [REDACTED] thanks"),
            (
                "[sudo] password for alex: hunter2\nSorry, try again.",
                "[sudo] password for alex: [REDACTED]\nSorry, try again."
            ),
            ("The password is Xyz!234.", "The password is [REDACTED]."),
            ("Username: alex Password: hunter2", "Username: alex Password: [REDACTED]"),
            ("pass: s3cret!", "pass: [REDACTED]"),
            ("login with pw=hunter&next=/home", "login with pw=[REDACTED]&next=/home"),
            ("{\"password\": \"hunter2\\\"quoted\"}", "{\"password\": \"[REDACTED]\"}"),
            ("echo 'hunter2' | sudo -S rm -rf /tmp/x", "echo [REDACTED] | sudo -S rm -rf /tmp/x"),
        ]
        for (input, expected) in cases {
            #expect(SecretRedactor.redact(input) == expected, "\(input)")
        }
    }

    @Test("Vendor keys, bearer tokens and private keys are redacted")
    func tokensAndKeysAreRedacted() {
        let secrets = [
            "sk-proj-4fQ9xT2LmZ8rV1bN7kW3pY6cH0dJ5sAa",
            "sk-ant-api03-Zx8Qw2Er4Ty6Ui8Op0As2Df4Gh6Jk8Lz",
            "ghp_1A2b3C4d5E6f7G8h9I0jK1l2M3n4O5p6Q7r8",
            "gho_16C7e42F292c6912E7710c838347Ae178B4a",
            "github_pat_11ABCDEFG0123456789_abcdefghijklmnopqrstuvwxyz",
            "AIzaSyD-9tSrke72PouQMnMX-a7eZSW0jkFMBWY",
            "xoxb-123456789012-1234567890123-AbCdEfGhIjKlMnOpQrStUvWx",
            "xoxp-123456789012-abcdefABCDEF",
            "AKIAIOSFODNN7EXAMPLE",
        ]
        for secret in secrets {
            let redacted = SecretRedactor.redact("key: \(secret) done")
            #expect(redacted == "key: [REDACTED] done", "\(secret)")
        }

        #expect(
            SecretRedactor.redact("curl -H 'Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.abc123' x")
                == "curl -H 'Authorization: Bearer [REDACTED]' x")

        let pem = """
            here is my key
            -----BEGIN OPENSSH PRIVATE KEY-----
            b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW
            QyNTUxOQAAACDx0bVCTkWQf9nXmSo5c+8q7H2n5ZQvR8Uq0z3p0jY7hQAAAJgX8Q0lF/EN
            -----END OPENSSH PRIVATE KEY-----
            thanks
            """
        #expect(SecretRedactor.redact(pem) == "here is my key\n[REDACTED]\nthanks")
        let cutOff =
            "-----BEGIN RSA PRIVATE KEY-----\nMIIEowIBAAKCAQEA0Z3VS5JJcds3xfn/ygWyF8PbnGy0AHB7MhgHcTz6sE2I2yPB\naFDrBz9vFqU4yQ\n\nCan you check it?"
        #expect(SecretRedactor.redact(cutOff) == "[REDACTED]\n\nCan you check it?")
    }

    @Test("Prose, math, code and addresses that only mention credentials are kept")
    func ordinaryTextIsKept() {
        let kept = [
            "The password is incorrect. Reset your password: open Settings and choose Passwords.",
            "sudo password is required for this step, and the sudo password was changed yesterday.",
            "Your password must be at least 12 characters; the passphrase is stored in Keychain.",
            "I'll pass: it's late. A boarding pass is 42A.",
            #"Let $\lambda = 2$ so that $\frac{\partial f}{\partial x} = \sum_{k=1}^{n} \sigma_k x^k$ and pass = 1."#,
            "func login(password: String?) -> Bool { guard let password = try? keychain.read() else { return false } }",
            "password = getpass()\nkwargs = dict(password=os.environ[\"PW\"], pw=None)\nif password == \"\": pass",
            "let password = passwordField.text; print(password.count)",
            "https://accounts.example.com/forgot-password?next=/settings#security and https://risk-desk.example.com/a",
            "Use sk-learn, the task-runner-for-big-projects-and-more, and Bearer tokens from the docs.",
            "Set PASSWORD=$PW and pass the --password <password> flag; ~~~~~~ masked as ****.",
            "Run echo hello | sudo tee /etc/motd",
        ]
        for text in kept {
            #expect(SecretRedactor.redact(text) == text, "\(text)")
        }
    }

    @Test("Redaction is idempotent")
    func redactionIsIdempotent() {
        let once = SecretRedactor.redact("my sudo password is hunter2 and key sk-proj-4fQ9xT2LmZ8rV1bN7kW3pY6cH0dJ")
        #expect(once == "my sudo password is [REDACTED] and key [REDACTED]")
        #expect(SecretRedactor.redact(once) == once)
    }

    @Test("A persisted JSON document keeps its structure and loses only its secrets")
    func jsonStringsAreRedactedInPlace() throws {
        struct Turn: Codable, Equatable {
            var prompt: String
            var reply: String
            var score: Double
            var done: Bool
            var at: Date
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let turns = [
            Turn(
                prompt: "my sudo password is pa\"ss\\w0rd, install it", reply: "Use https://example.com/a/b",
                score: 0.1, done: true, at: Date(timeIntervalSince1970: 1_800_000_000)),
            Turn(
                prompt: "Token: ghp_1A2b3C4d5E6f7G8h9I0jK1l2M3n4O5p6Q7r8", reply: "$x^2$", score: 3, done: false,
                at: .distantPast),
        ]
        let data = try encoder.encode(turns)
        let redacted = try #require(SecretRedactor.redactStrings(inJSON: data))
        let text = String(decoding: redacted, as: UTF8.self)
        #expect(!text.contains("w0rd") && !text.contains("ghp_"))
        #expect(text.contains("https://example.com/a/b"))

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var expected = turns
        expected[0].prompt = "my sudo password is [REDACTED], install it"
        expected[1].prompt = "Token: [REDACTED]"
        #expect(try decoder.decode([Turn].self, from: redacted) == expected)
        #expect(SecretRedactor.redactStrings(inJSON: Data("not json".utf8)) == nil)
    }

    @Test("Form-encoded and query-encoded known secrets are redacted")
    func formEncodedKnownSecretsAreRedacted() {
        let secret = "p@ss&word+1=2 with space?"
        let strictEncoded = "p%40ss%26word%2B1%3D2%20with%20space%3F"
        let formEncoded = "p%40ss%26word%2B1%3D2+with+space%3F"
        let leaked = "body=pw=\(strictEncoded)&alt=\(formEncoded)&raw=\(secret)"
        let scrubbed = SecretRedactor.redact(leaked, knownSecrets: [secret])
        #expect(!scrubbed.contains("p%40ss"))
        #expect(!scrubbed.contains("%26word"))
        #expect(!scrubbed.contains(secret))
        #expect(scrubbed == "body=pw=[REDACTED]&alt=[REDACTED]&raw=[REDACTED]")

        let rfcSecret = "a/b!c(d)*e,f$g[h]&i+j k"
        let rfcUpper = "a%2Fb%21c%28d%29%2Ae%2Cf%24g%5Bh%5D%26i%2Bj%20k"
        let rfcLower = "a%2fb%21c%28d%29%2ae%2cf%24g%5bh%5d%26i%2bj%20k"
        let formLower = "a%2fb%21c%28d%29%2ae%2cf%24g%5bh%5d%26i%2bj+k"
        let mixed = "u=\(rfcUpper)&l=\(rfcLower)&f=\(formLower)"
        let rfcScrubbed = SecretRedactor.redact(mixed, knownSecrets: [rfcSecret])
        #expect(rfcScrubbed == "u=[REDACTED]&l=[REDACTED]&f=[REDACTED]")
    }
}
