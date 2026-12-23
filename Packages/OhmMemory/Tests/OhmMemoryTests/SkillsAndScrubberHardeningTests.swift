import Foundation
import Testing

@testable import OhmMemory

/// Synthetic fixtures only: every token is assembled from a prefix plus repeated filler so no real credential
/// (or push-protection-shaped literal) ever lands in source.
private func fill(_ unit: String, _ count: Int) -> String { String(repeating: unit, count: count) }

@Suite("Site skill boundaries and secret scrubber hardening")
struct SkillsAndScrubberHardeningTests {
    private static let newSkills: Set<String> = [
        "stripe-docs", "hugging-face", "npm", "pypi", "crates", "wolfram-alpha", "cambridge-dictionary",
    ]

    @Test("Every skill matches its domain and subdomains but never spoofed look-alike hosts")
    func everySkillDomainBoundary() {
        for skill in SkillsCatalog.list() {
            let domain = skill.domain
            #expect(SkillsCatalog.site(for: domain)?.name == skill.name, "\(domain)")
            #expect(SkillsCatalog.site(for: "a.b." + domain)?.name == skill.name, "subdomain of \(domain)")
            #expect(
                SkillsCatalog.site(for: domain.uppercased() + ".")?.name == skill.name, "case/trailing dot \(domain)")
            for spoof in [
                "not" + domain, "evil-" + domain, domain + ".evil.org", domain + "evil.com",
                domain.replacingOccurrences(of: ".", with: "-"),
            ] {
                #expect(SkillsCatalog.site(for: spoof) == nil, "\(spoof) must not match \(skill.name)")
            }
        }
        for spoof in [
            "evilgithub.com", "notgithub.com", "github.com.evil.org", "evilyoutu.be", "twitter.com.evil.org",
            "notdocs.rs", "myhf.co", "notion.so.evil.org", "huggingface.co.evil.org", "github.io", "foo.github.io",
        ] {
            #expect(SkillsCatalog.site(for: spoof) == nil, "\(spoof)")
        }
        for host in [nil, "", "   ", ".", ".."] as [String?] {
            #expect(SkillsCatalog.site(for: host) == nil)
        }
        #expect(SkillsCatalog.site(for: "gist.github.com")?.name == "github")
        #expect(SkillsCatalog.site(for: "hf.co")?.name == "hugging-face")
        #expect(SkillsCatalog.site(for: "www.npmjs.com")?.name == "npm")
        #expect(SkillsCatalog.site(for: "docs.rs")?.name == "crates")
        #expect(SkillsCatalog.site(for: "www.notion.com")?.name == "notion")
        #expect(SkillsCatalog.site(for: "maps.google.com") == nil)
        #expect(SkillsCatalog.site(for: "stripe.com") == nil)
        #expect(SkillsCatalog.site(for: "www.wolframalpha.com")?.name == "wolfram-alpha")
        #expect(SkillsCatalog.site(for: "dictionary.cambridge.org")?.name == "cambridge-dictionary")
        #expect(SkillsCatalog.site(for: "cambridge.org") == nil)
    }

    @Test("Skills stay within word budgets, use current probe tools, and carry no stale selectors")
    func skillBudgetsAndFreshness() throws {
        let skills = try SkillsCatalog.list().map { try #require(SkillsCatalog.show(name: $0.name)) }
        #expect(Set(skills.map(\.name)).count == skills.count)
        #expect(Self.newSkills.isSubset(of: Set(skills.map(\.name))))
        for skill in skills {
            let words = skill.markdown.split(whereSeparator: \.isWhitespace).count
            #expect(words <= 220, "\(skill.name) has \(words) words")
            if Self.newSkills.contains(skill.name) {
                #expect(words <= 120, "\(skill.name) has \(words) words")
            }
            #expect(skill.markdown.hasPrefix("# Skill: "))
            #expect(skill.domain == skill.domain.lowercased() && !skill.summary.isEmpty)
            for stale in [".tabnav-tabs", "openBackgroundTab", "page.read", "page.close", "sleep(", "waitForSelector"] {
                #expect(!skill.markdown.contains(stale), "\(skill.name) still references \(stale)")
            }
        }
        #expect(skills.first { $0.name == "amazon" }?.markdown.contains("browser_open(urls:") == true)
        // Live lab: the open page already answers these; detours to `.md` or registry JSON cost turns (and Stripe's
        // `/api/payment_intents/object.md` waits on a checkout approval in hands-free turns).
        for name in ["stripe-docs", "npm"] {
            let markdown = try #require(SkillsCatalog.show(name: name)).markdown
            #expect(
                markdown.contains("`browser_read` ") && !markdown.contains("Append `.md` to any")
                    && !markdown.contains("Fast facts"), "\(name)")
        }
        let arxiv = try #require(SkillsCatalog.show(name: "arxiv")).markdown
        #expect(arxiv.contains("/search/advanced") && arxiv.contains("journal_ref") && arxiv.contains("2023-11-01"))
        let github = try #require(SkillsCatalog.show(name: "github")).markdown
        #expect(
            github.contains("api.github.com/repos/<owner>/<repo>/commits") && github.contains("sort:created-asc")
                && github.contains("/releases/latest") && github.contains("/tags"))
        let hf = try #require(SkillsCatalog.show(name: "hugging-face")).markdown
        #expect(hf.contains("license=license:apache-2.0") && hf.contains("datasets-server.huggingface.co/first-rows"))
        let wolfram = try #require(SkillsCatalog.show(name: "wolfram-alpha")).markdown
        #expect(wolfram.contains("wolframalpha.com/input?i=") && wolfram.contains("<img alt>"))
        let cambridge = try #require(SkillsCatalog.show(name: "cambridge-dictionary")).markdown
        #expect(cambridge.contains("dictionary.cambridge.org/dictionary/english/"))
    }

    @Test("Scrubber redacts every modern credential shape and keeps surrounding text readable")
    func scrubberPositiveMatrix() {
        let jwt = "eyJ" + fill("hbGc", 4) + ".eyJ" + fill("zdWI", 4) + "." + fill("Sig_", 4)
        let cases: [(input: String, kind: String, secret: String)] = [
            ("key sk-\(fill("Ab3x", 12)) here", "api_key", fill("Ab3x", 12)),
            ("key sk-proj-\(fill("Xy9_", 10)) here", "api_key", fill("Xy9_", 10)),
            ("key sk-ant-api03-\(fill("Qz8-", 20)) here", "api_key", fill("Qz8-", 20)),
            ("ghp_\(fill("A1b2", 9))", "github_token", fill("A1b2", 9)),
            ("gho_\(fill("C3d4", 9))", "github_token", fill("C3d4", 9)),
            ("ghs_\(fill("E5f6", 9))", "github_token", fill("E5f6", 9)),
            ("github_pat_\(fill("G7h8_", 16))", "github_token", fill("G7h8_", 16)),
            ("AKIA\(fill("Z7Q2", 4))", "aws_access_key", fill("Z7Q2", 4)),
            ("xoxb-\(fill("1234-", 4))abcdef", "slack_token", fill("1234-", 4)),
            ("xoxp-\(fill("5678-", 4))abcdef", "slack_token", fill("5678-", 4)),
            ("xoxa-\(fill("9012-", 4))abcdef", "slack_token", fill("9012-", 4)),
            ("https://hooks.slack.com/services/T000/B000/\(fill("Wh00k", 5))", "slack_token", fill("Wh00k", 5)),
            ("sk_" + "live_\(fill("St4r", 6))", "api_key", fill("St4r", 6)),
            ("rk_" + "live_\(fill("Rk5t", 6))", "api_key", fill("Rk5t", 6)),
            ("whsec_\(fill("Wh5c", 8))", "api_key", fill("Wh5c", 8)),
            ("hf_\(fill("Hf9g", 9))", "api_key", fill("Hf9g", 9)),
            ("AIza\(fill("Gk2_", 9))", "google_api_key", fill("Gk2_", 9)),
            ("session \(jwt) end", "jwt", fill("zdWI", 4)),
            ("send Bearer \(fill("tok3n.", 4)) now", "auth_header", fill("tok3n.", 4)),
            ("Authorization: Basic dXNlcjpwYXNz", "auth_header", "dXNlcjpwYXNz"),
            (
                "-----BEGIN RSA PRIVATE KEY-----\n\(fill("MIIBOgIBAAJBAK", 3))\n-----END RSA PRIVATE KEY-----",
                "private_key", "MIIBOgIBAAJBAK"
            ),
            (
                "-----BEGIN PRIVATE KEY-----\n\(fill("MIIEvQIBADANBg", 3))\n\(fill("kqhkiG9w0BAQEF", 3))",
                "private_key", "kqhkiG9w0BAQEF"
            ),
            (
                "-----BEGIN PGP PRIVATE KEY BLOCK-----\n\(fill("lQOYBGP", 4))\n-----END PGP PRIVATE KEY BLOCK-----",
                "private_key", "lQOYBGP"
            ),
            ("otpauth://totp/Acme:alice?secret=\(fill("JBSW", 4))&issuer=Acme", "otpauth_uri", fill("JBSW", 4)),
            ("clone https://alice:hunter2@git.example.com/repo.git", "url_credentials", "hunter2"),
            ("postgres://admin:pa55w0rd@db.internal:5432/app", "url_credentials", "pa55w0rd"),
            (#"{"password": "correct horse"}"#, "assigned_secret", "correct horse"),
            ("access_token=\(fill("abcXYZ", 3))&page=2", "assigned_secret", fill("abcXYZ", 3)),
        ]
        for (input, kind, secret) in cases {
            let (scrubbed, kinds) = MemoryRiskScanner.scrubSecrets(input)
            #expect(kinds.contains(kind), "\(kind) missed in \(input)")
            #expect(!scrubbed.contains(secret), "\(secret) leaked: \(scrubbed)")
            #expect(scrubbed.contains("[REDACTED:"))
        }
        // Readability: hosts, keywords, and neighbouring prose survive.
        #expect(
            MemoryRiskScanner.scrubSecrets("clone https://alice:hunter2@git.example.com/repo.git").scrubbed
                == "clone https://[REDACTED:credentials]@git.example.com/repo.git")
        #expect(
            MemoryRiskScanner.scrubSecrets("send Bearer \(fill("tok3n.", 4)) now").scrubbed
                == "send Bearer [REDACTED:token] now")
        #expect(
            MemoryRiskScanner.scrubSecrets("access_token=\(fill("abcXYZ", 3))&page=2").scrubbed
                == "access_token= [REDACTED:secret]&page=2")
        #expect(MemoryRiskScanner.scrubSecrets("Authorization: Bearer \(jwt)").detectedKinds == ["jwt"])
    }

    @Test("Scrubber leaves SHAs, UUIDs, URLs, prose, and code identifiers untouched")
    func scrubberNegativeMatrix() {
        let untouched = [
            "Fixed in commit 3f9e780384f91e16a1ac9c27038e03981473b0c2 (short a1ac9c2).",
            "Request id 123e4567-e89b-12d3-a456-426614174000 and uuid 550E8400-E29B-41D4-A716-446655440000.",
            "Basic internationalization support landed; Bearer bonds are risky.",
            "Use sk-learn-compatible-estimators with the disk-cache-eviction-policy-v2 flag.",
            "See https://github.com/WebKit/WebKit/commit/a1ac9c2 and https://example.com:8443/a@b?q=1.",
            "git@github.com:owner/repo.git and mailto:dev@example.com",
            "let tokenCount = 5; maxTokens: 4096; token = getToken(); password: string;",
            "apiKey = process.env.API_KEY",
            "-----BEGIN PUBLIC KEY----- is safe to share.",
            "The Authorization header is required for AKIA-style keys.",
            "User prefers 2-space indentation in Swift files.",
        ]
        for text in untouched {
            let (scrubbed, kinds) = MemoryRiskScanner.scrubSecrets(text)
            #expect(scrubbed == text, "mangled: \(scrubbed)")
            #expect(kinds.isEmpty, "\(kinds) on \(text)")
        }
    }

    @Test("Scrubbing a large note stays fast with no catastrophic backtracking")
    func scrubberPerformance() {
        let line =
            "Prose about bearer tokens, api docs, sk-learn, -----BEGIN PRIVATE KEY----- \(fill("A", 400)) and password: hunter2.\n"
        let big = fill(line, 400)
        let start = ContinuousClock.now
        let (scrubbed, kinds) = MemoryRiskScanner.scrubSecrets(big)
        #expect(ContinuousClock.now - start < .seconds(2))
        #expect(kinds.contains("private_key") && kinds.contains("assigned_secret") && !scrubbed.contains("hunter2"))
    }

    @Test("A note never keeps the password or secret query values of the address it came from")
    func noteRedactsItsSource() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ohm-scrub-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let vault = MemoryVault(
            rootDirectory: dir, searchIndex: MemorySearchIndex(databaseURL: dir.appendingPathComponent("index.sqlite")))
        let context = MemoryAccessContext(spaceID: "space-a", isPrivateSpace: false)
        for (source, kept) in [
            (
                "https://alice:hunter2@docs.example.com/cb?access_token=abc123xyz&page=2#top",
                "https://docs.example.com/cb?access_token=REDACTED&page=2#top"
            ),
            ("https://example.com/a?q=swift+testing", "https://example.com/a?q=swift+testing"),
            ("turn/0f3a", "turn/0f3a"),
        ] {
            let note = try #require(
                await vault.proposeNote(
                    "Settings live under the header menu", kind: .note, scope: .space(id: "space-a"), context: context,
                    sourceRef: source))
            #expect(note.metadata.sourceRef == kept)
            let file = try String(contentsOf: dir.appendingPathComponent(note.relativePath), encoding: .utf8)
            #expect(!file.contains("hunter2") && !file.contains("abc123xyz"))
        }
    }
}
