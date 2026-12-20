import Foundation
import Testing

@testable import OhmCore

private func url(_ string: String) -> URL {
    guard let url = URL(string: string) else { fatalError("bad test URL: \(string)") }
    return url
}

// MARK: - PublicSuffix

@Suite("PublicSuffix")
struct PublicSuffixTests {
    @Test("Registrable domain for multi-part and hosting suffixes")
    func registrableDomains() {
        let cases: [(input: String, expected: String)] = [
            ("www.bbc.co.uk", "bbc.co.uk"),
            ("news.bbc.co.uk", "bbc.co.uk"),
            ("bbc.co.uk", "bbc.co.uk"),
            ("www.bbc.org.uk", "bbc.org.uk"),
            ("shop.example.com.au", "example.com.au"),
            ("kyoto.example.co.jp", "example.co.jp"),
            ("www.uol.com.br", "uol.com.br"),
            ("a.b.co.in", "b.co.in"),
            ("nz.example.co.nz", "example.co.nz"),
            ("project.user.github.io", "user.github.io"),
            ("user.github.io", "user.github.io"),
            ("preview.myapp.vercel.app", "myapp.vercel.app"),
            ("site.netlify.app", "site.netlify.app"),
            ("a.pages.dev", "a.pages.dev"),
            ("api.myproj.appspot.com", "myproj.appspot.com"),
            ("bucket.s3.amazonaws.com", "bucket.s3.amazonaws.com"),
            ("www.example.com", "example.com"),
            ("example.com", "example.com"),
        ]
        for (input, expected) in cases {
            #expect(PublicSuffix.etldPlusOne(for: input) == expected, "input \(input)")
        }
    }

    @Test("Normalizes case, trailing dots, IP literals, and localhost")
    func normalization() {
        #expect(PublicSuffix.etldPlusOne(for: "WWW.Example.COM.") == "example.com")
        #expect(PublicSuffix.etldPlusOne(for: "localhost") == "localhost")
        #expect(PublicSuffix.etldPlusOne(for: "127.0.0.1") == "127.0.0.1")
        #expect(PublicSuffix.etldPlusOne(for: "[::1]") == "::1")
        #expect(PublicSuffix.etldPlusOne(for: url("https://www.bbc.co.uk/news")) == "bbc.co.uk")
        #expect(PublicSuffix.normalizedHost(" Example.COM. ") == "example.com")
        #expect(PublicSuffix.normalizedHost("[::1]") == "::1")
        #expect(PublicSuffix.normalizedHost("example.com..") == "example.com")
        #expect(PublicSuffix.normalizedHost("xn--bcher-kva.example") == "xn--bcher-kva.example")
    }

    @Test("Host matching enforces domain boundaries")
    func hostBoundaryMatching() {
        #expect(PublicSuffix.isHost("google.com", orUnder: "google.com"))
        #expect(PublicSuffix.isHost("mail.google.com", orUnder: "google.com"))
        #expect(!PublicSuffix.isHost("evilgoogle.com", orUnder: "google.com"))
        #expect(!PublicSuffix.isHost("a.b", orUnder: "b.c"))
    }
}

// MARK: - SitePolicy

@Suite("SitePolicy")
struct SitePolicyTests {
    @Test("Policies saved before the Doctor fields existed decode with both fixes off")
    func decodesLegacyPolicy() throws {
        let fresh = SitePolicy(
            profileID: UUID(),
            etld1: "example.com",
            cosmeticFiltersDisabled: true,
            allowThirdPartySignIn: true
        )
        var legacy = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(fresh)) as? [String: Any]
        )
        legacy["cosmeticFiltersDisabled"] = nil
        legacy["allowThirdPartySignIn"] = nil

        let decoded = try JSONDecoder().decode(
            SitePolicy.self,
            from: JSONSerialization.data(withJSONObject: legacy)
        )
        #expect(decoded.etld1 == "example.com")
        #expect(!decoded.cosmeticFiltersDisabled)
        #expect(!decoded.allowThirdPartySignIn)
    }

    @Test("Doctor fields survive a round trip")
    func roundTripsDoctorFields() throws {
        let policy = SitePolicy(
            profileID: UUID(),
            etld1: "example.com",
            cosmeticFiltersDisabled: true,
            allowThirdPartySignIn: true
        )
        let decoded = try JSONDecoder().decode(SitePolicy.self, from: JSONEncoder().encode(policy))
        #expect(decoded == policy)
    }
}

// MARK: - StateMachinesAndOhmTokens

@Suite("StateMachinesAndOhmTokens")
struct StateMachinesAndOhmTokensTests {
    @Test("DrivingSession enforces session, human takeover, kill switch, and attached tab invariants")
    func drivingSession() {
        var session = DrivingSession()
        #expect(!session.sessionActive && !session.agentCanDispatch)

        session.start(attachedTabs: 0)
        #expect(session.sessionActive && !session.agentCanDispatch)

        session.start(attachedTabs: 2)
        #expect(session.sessionActive && session.agentCanDispatch && session.attachedTabCount == 2)

        session.humanTakeover()
        #expect(session.humanDriving && !session.agentCanDispatch)

        session.handBack(attachedTabs: 2)
        #expect(!session.humanDriving && session.agentCanDispatch)

        let prevGen = session.stopGeneration
        session.hardwareKill()
        #expect(session.killRevoked && !session.agentCanDispatch && !session.sessionActive)
        #expect(session.stopGeneration == prevGen + 1)

        session.handBack(attachedTabs: 1)
        #expect(!session.agentCanDispatch)

        session.start(attachedTabs: 1)
        #expect(session.agentCanDispatch)
        session.stop()
        #expect(!session.sessionActive && !session.agentCanDispatch && session.attachedTabCount == 0)
    }

    @Test("ScopeTaintGate isolates Private Spaces, keepOnThisMac, and tainted credentialed egress")
    func scopeTaintGate() {
        var gate = ScopeTaintGate()
        gate.configure(attachedTabs: 3, isPrivate: true, keepOnThisMac: true)
        #expect(gate.isPrivateSpace && gate.readGrants == 0)
        gate.requestCloudDispatch()
        #expect(!gate.cloudDispatchAllowed)

        gate.configure(attachedTabs: 2, isPrivate: false, keepOnThisMac: false)
        #expect(gate.readGrants == 2)
        gate.requestCloudDispatch()
        #expect(gate.cloudDispatchAllowed)
        gate.requestOutOfScopeEgress(approved: true)
        #expect(gate.egressAllowed)

        gate.markReadUntrusted()
        #expect(gate.readUntrusted && gate.egressAllowed)
        gate.markReadCredentialed()
        #expect(gate.readUntrusted && gate.readCredentialed && !gate.egressAllowed)
        gate.requestOutOfScopeEgress(approved: true)
        #expect(!gate.egressAllowed)

        // Taint persists across configure until resetForNewRun
        gate.configure(attachedTabs: 1, isPrivate: false, keepOnThisMac: false)
        #expect(gate.readUntrusted && gate.readCredentialed)

        gate.resetForNewRun(isPrivate: false, keepOnThisMac: true)
        #expect(!gate.readUntrusted && !gate.readCredentialed && !gate.egressAllowed)
        gate.requestCloudDispatch()
        #expect(!gate.cloudDispatchAllowed)
    }

    @Test("DispatchGrantGate enforces single-use dispatch, mutation invalidation, expiry, and stop revocation")
    func dispatchGrantGate() {
        var gate = DispatchGrantGate()
        let emptyAttempt = gate.attemptDispatch()
        #expect(!emptyAttempt)

        gate.issueGrant(bindingValid: false)
        let invalidAttempt = gate.attemptDispatch()
        #expect(!invalidAttempt)
        #expect(!gate.dispatched)

        gate.issueGrant(bindingValid: true)
        let firstAttempt = gate.attemptDispatch()
        #expect(firstAttempt)
        #expect(gate.dispatched)
        // Replay attempt must fail and consume the grant
        let replayAttempt = gate.attemptDispatch()
        #expect(!replayAttempt)
        #expect(gate.grantConsumed && !gate.grantIssued && !gate.dispatched)

        gate.issueGrant(bindingValid: true)
        gate.invalidateOnMutation()
        let mutatedAttempt = gate.attemptDispatch()
        #expect(!mutatedAttempt)

        gate.issueGrant(bindingValid: true)
        gate.expire()
        let expiredAttempt = gate.attemptDispatch()
        #expect(!expiredAttempt)

        gate.issueGrant(bindingValid: true)
        gate.revokeByStop()
        let revokedAttempt = gate.attemptDispatch()
        #expect(!revokedAttempt)
    }

    @Test("SpendGovernor enforces reserve-then-settle cap, non-negativity, and period reset")
    func spendGovernor() {
        var governor = SpendGovernor(capMicros: 1_000)
        #expect(governor.capMicros == 1_000)
        let overCap = governor.reserve(micros: 1_200)
        #expect(!overCap)
        let reserved400 = governor.reserve(micros: 400)
        #expect(reserved400)
        #expect(governor.hasPendingReservation && governor.reservedMicros == 400)
        // Cannot reserve twice or reset period while pending
        let secondReserve = governor.reserve(micros: 100)
        #expect(!secondReserve)
        governor.resetPeriod(newCapMicros: 2_000)
        #expect(governor.capMicros == 1_000)

        governor.settle(actualMicros: 250)
        #expect(governor.committedMicros == 250 && governor.reservedMicros == 0 && !governor.hasPendingReservation)

        let reserved750 = governor.reserve(micros: 750)
        #expect(reserved750)
        governor.releaseUncancelled()
        #expect(governor.reservedMicros == 0 && !governor.hasPendingReservation)

        governor.resetPeriod(newCapMicros: 2_000)
        #expect(governor.capMicros == 2_000 && governor.committedMicros == 0)
    }

    @Test("MemoryQuarantineGate enforces Private Space silence, exact-hash gating, risk chips, and FTS invariance")
    func memoryQuarantineGate() {
        var gate = MemoryQuarantineGate()
        gate.propose(isPrivate: true, webDerived: true, riskChip: true)
        #expect(!gate.bulkKeepAllowed && !gate.publishedReadable && !gate.indexedInFTS)
        gate.acceptExactHash()
        gate.indexIfPublished()
        #expect(!gate.publishedReadable && !gate.indexedInFTS)

        gate.propose(isPrivate: false, webDerived: true, riskChip: true)
        #expect(!gate.bulkKeepAllowed && !gate.publishedReadable && !gate.indexedInFTS)
        gate.indexIfPublished()
        #expect(!gate.indexedInFTS)

        gate.acceptExactHash()
        #expect(gate.hashAccepted && gate.publishedReadable)
        gate.indexIfPublished()
        #expect(gate.indexedInFTS)

        gate.reject()
        #expect(!gate.hashAccepted && !gate.publishedReadable && !gate.indexedInFTS)
    }

    @Test("TrustDialMode.strictest picks the most restrictive authority level")
    func trustDialModeStrictest() {
        #expect(TrustDialMode.strictest(.look, .handsFree) == .look)
        #expect(TrustDialMode.strictest(.handsFree, .look) == .look)
        #expect(TrustDialMode.strictest(.ask, .handsFree) == .ask)
        #expect(TrustDialMode.strictest(.ask, .look) == .look)
        #expect(TrustDialMode.strictest(.handsFree, .handsFree) == .handsFree)
    }

    @Test("SpaceTint provides distinct dark and light Ohm ambient gradient stops")
    func spaceTintPalette() {
        for tint in SpaceTint.allCases {
            let light = tint.backdrop(isDark: false)
            let dark = tint.backdrop(isDark: true)
            #expect(light[0] != light[1] && dark[0] != dark[1])
            #expect(dark[0] != light[0])
        }
    }

    @Test("A Space saved before themes decodes with no theme; a damaged theme falls back instead of failing")
    func legacyAndDamagedThemeDecode() throws {
        let legacy =
            #"{"id":"\#(UUID())","profileID":"\#(UUID())","name":"Work","symbolName":"briefcase","tint":2,"kind":"project","isLocked":false}"#
        let space = try JSONDecoder().decode(BrowserSpace.self, from: Data(legacy.utf8))
        #expect(space.theme == nil && space.tint == .sage)

        let damaged =
            #"{"id":"\#(UUID())","profileID":"\#(UUID())","name":"X","symbolName":"star","tint":1,"kind":"everyday","isLocked":false,"theme":{"preset":"aurora","stops":"oops","intensity":"x"}}"#
        let tolerant = try JSONDecoder().decode(BrowserSpace.self, from: Data(damaged.utf8))
        #expect(tolerant.theme?.preset == nil && tolerant.theme?.stops == [SpaceTheme.Preset.mist.accentHex])

        let wrongType =
            #"{"id":"\#(UUID())","profileID":"\#(UUID())","name":"X","symbolName":"star","tint":1,"kind":"everyday","isLocked":false,"theme":42}"#
        #expect(try JSONDecoder().decode(BrowserSpace.self, from: Data(wrongType.utf8)).theme == nil)
    }

    @Test("RemoteApprovalRequest decodes legacy payloads without targetButtonTitle")
    func approvalRequestBackwardCompatibleDecode() throws {
        let legacy: [String: Any] = [
            "id": UUID().uuidString,
            "domain": "github.com",
            "actionTitle": "Merge PR #12",
            "impactSummary": "Merges branch",
            "reversibility": "siteCanUndo",
            "editableFields": [:],
            "modelNote": "",
            "requiresBiometry": true,
        ]
        let data = try JSONSerialization.data(withJSONObject: legacy)
        let decoded = try JSONDecoder().decode(RemoteApprovalRequest.self, from: data)
        #expect(decoded.targetButtonTitle == "Merge PR #12")
    }
}
