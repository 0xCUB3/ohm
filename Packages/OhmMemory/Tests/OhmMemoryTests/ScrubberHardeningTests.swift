import Foundation
import Testing

@testable import OhmMemory

/// Synthetic fixtures only: every token is assembled from a prefix plus repeated filler so no real credential
/// (or push-protection-shaped literal) ever lands in source.
private func fill(_ unit: String, _ count: Int) -> String { String(repeating: unit, count: count) }

@Suite("Secret scrubber hardening")
struct ScrubberHardeningTests {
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

        // Natural-language password phrasings (bare, quoted, backticked, and qualified) redact cleanly.
        for (input, secret) in [
            ("I use the password W50swordfish99 for staging", "W50swordfish99"),
            ("For kubernetes I use the password \"W50quoted77\" daily", "W50quoted77"),
            ("I'm using the password 'W50single88' now", "W50single88"),
            ("Log in with the password `W50tick99` here", "W50tick99"),
            ("I use this password W50this44 for CI", "W50this44"),
            ("I use the staging password W50stage33 for deploys", "W50stage33"),
            ("The terraform password W50bare55 works", "W50bare55"),
        ] {
            let result = MemoryRiskScanner.scrubSecrets(input)
            #expect(!result.scrubbed.contains(secret), "leaked \(secret) in: \(result.scrubbed)")
            #expect(result.detectedKinds.contains("spoken_secret"), "missed kind for: \(input)")
        }
        let safePhrase = "You should use the password generator instead."
        #expect(MemoryRiskScanner.scrubSecrets(safePhrase).scrubbed == safePhrase)
        #expect(MemoryRiskScanner.scrubSecrets(safePhrase).detectedKinds.isEmpty)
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
