import XCTest

@testable import Ohm

@MainActor
final class WebKitSessionCookieArchiveTests: XCTestCase {
    func testSaveLoadAndSiteAndProfileErasure() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ohm-session-cookies-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let archive = WebKitSessionCookieArchive(directory: directory)
        let profileID = UUID()
        let wide = SiteCookie(
            name: "wide", value: "1", domain: "youtube.com", hostOnly: false, path: "/",
            expires: nil, secure: false, httpOnly: false, sameSite: .lax, partition: nil)
        let other = SiteCookie(
            name: "theme", value: "dark", domain: "example.com", hostOnly: true, path: "/",
            expires: nil, secure: true, httpOnly: false, sameSite: .strict, partition: nil)

        archive.save([wide, other], for: profileID)
        XCTAssertEqual(archive.load(for: profileID), [wide, other])

        // Clearing youtube.com drops YouTube's session cookie and leaves unrelated sites intact.
        archive.removeSites(["www.youtube.com"], for: profileID)
        XCTAssertEqual(archive.load(for: profileID), [other])

        // Profile erasure removes the archive file completely.
        archive.remove(for: profileID)
        XCTAssertEqual(archive.load(for: profileID), [])
    }

    func testEphemeralArchiveNeverWritesToDisk() {
        let archive = WebKitSessionCookieArchive(directory: nil)
        let profileID = UUID()
        let cookie = SiteCookie(
            name: "wide", value: "1", domain: "youtube.com", hostOnly: false, path: "/",
            expires: nil, secure: false, httpOnly: false, sameSite: .lax, partition: nil)
        archive.save([cookie], for: profileID)
        XCTAssertEqual(archive.load(for: profileID), [])
    }
}
