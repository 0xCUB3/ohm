import Foundation
import Testing
@testable import OhmCore

@Suite("macOS round 2 regressions: command bar idle list, site monograms, device glyphs")
@MainActor
struct Round2RegressionTests {
    private func commandID(_ result: CommandBarResult) -> String? {
        if case .command(let id, _) = result.kind { return id }
        return nil
    }

    @Test("Idle Cmd-L omits Link a device and Expand or dock Ask chat, and typing still finds them")
    func idleCommandBarOmitsNoiseCommands() {
        let store = BrowserStore.sample(includeSampleRemoteDevices: false)
        let idleCommandIDs = store.rankCommandBar(query: "").compactMap(commandID)
        #expect(!idleCommandIDs.contains("link-device"))
        #expect(!idleCommandIDs.contains("toggle-ask-expanded"))

        let typedCommandIDs = store.rankCommandBar(query: "pair").compactMap(commandID)
        #expect(typedCommandIDs.contains("link-device"))
        let expandIDs = store.rankCommandBar(query: "expand").compactMap(commandID)
        #expect(expandIDs.contains("toggle-ask-expanded"))
    }

    @Test("SiteMonogram keys on the registrable domain, so subdomains share a letter and color")
    func siteMonogramUsesRegistrableDomain() {
        #expect(SiteMonogram.forHost("news.ycombinator.com").letters == "Y")
        #expect(SiteMonogram.forHost("ycombinator.com").letters == "Y")

        let subdomain = SiteMonogram.forHost("blog.example.dev")
        let apex = SiteMonogram.forHost("example.dev")
        #expect(subdomain.letters == "E")
        #expect(subdomain == apex)
    }

    @Test("Mac Studio gets its own glyph instead of the Mac mini's")
    func macStudioHasOwnGlyph() {
        #expect(DeviceKind.macStudio.symbolName == "macstudio")
        #expect(DeviceKind.macStudio.symbolName != DeviceKind.macDesktop.symbolName)
        #expect(DeviceKind.macStudio.isMac)
        #expect(DeviceKind(rawValue: DeviceKind.macStudio.rawValue) == .macStudio)
    }
}
