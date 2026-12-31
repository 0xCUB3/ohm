import Foundation
import Testing

@testable import Ohm

@Suite("Commands an engine runs once it starts")
struct DeferredEngineCommandsTests {
    @Test("An erasure takes back the cookies it covers, and nothing else, in order")
    func erasureTakesBackWaitingCookies() {
        let (profile, other) = (UUID(), UUID())
        func write(_ profileID: UUID, _ domains: String...) -> WriteSiteCookies {
            WriteSiteCookies(
                profileID: profileID, url: "https://www.youtube.com/",
                cookies: domains.map {
                    SiteCookie(
                        name: "SID", value: "1", domain: $0, hostOnly: false, path: "/", expires: nil, secure: true,
                        httpOnly: true, sameSite: .lax, partition: nil)
                }, writingID: UUID())
        }
        let writes = [
            write(profile, "youtube.com", "google.com"), write(profile, "example.com"), write(other, "google.com"),
        ]
        /// The writes `erasure` leaves waiting, which stay between the commands around them.
        func left(by erasure: EngineCommand) -> [Int] {
            var waiting = DeferredEngineCommands()
            waiting.append([100], saying: nil)
            for (index, write) in writes.enumerated() {
                waiting.append([UInt8(index)], saying: .writeSiteCookies(write))
            }
            waiting.append([101], saying: .closePage(ClosePage(pageID: UUID(), keepsState: true)))
            let removed = waiting.removeWrites(erasedBy: erasure)
            let bytes = waiting.bytes.map { Int($0[0]) }
            #expect(bytes.first == 100 && bytes.last == 101)
            let kept = Array(bytes.dropFirst().dropLast())
            #expect(removed == writes.indices.filter { !kept.contains($0) }.map { writes[$0] })
            return kept
        }
        func sites(_ hosts: [String], _ categories: [BrowsingDataCategory] = [.siteData]) -> EngineCommand {
            .eraseSiteData(
                EraseSiteData(
                    profileID: profile, ephemeral: false, hosts: hosts, categories: categories, erasureID: UUID()))
        }
        func browsing(_ categories: [BrowsingDataCategory]) -> EngineCommand {
            .eraseBrowsingData(
                EraseBrowsingData(
                    profileID: profile, ephemeral: false, since: nil, categories: categories, erasureID: UUID()))
        }

        let whole = EraseProfileData(profileID: profile, ephemeral: false, erasureID: UUID())
        #expect(left(by: .eraseProfileData(whole)) == [2])
        #expect(left(by: browsing([.siteData, .cache])) == [2])
        #expect(left(by: browsing([.cache])) == [0, 1, 2])
        // A sign-in goes whole, with the host that keeps it.
        #expect(left(by: sites(["accounts.google.com"])) == [1, 2])
        #expect(left(by: sites(["www.example.com"])) == [0, 2])
        #expect(left(by: sites(["youtube.com"], [.cache])) == [0, 1, 2])
    }
}
