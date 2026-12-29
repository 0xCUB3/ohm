import Foundation
import Testing

@testable import OhmCore

/// What a CSV file becomes: every row one item, values exactly as exported, only web addresses as
/// websites, and a file that can't be trusted refused whole.
@Suite("CSV password import")
struct VaultCSVImporterTests {
    private static let link = "otpauth://totp/Example:alice?secret=JBSWY3DPEHPK3PXP&issuer=Example&digits=8&period=60"

    private static func items(_ text: String) throws -> [CXFImportedItem] {
        try VaultCSVImporter.decode(Data(text.utf8), named: "passwords.csv").items
    }

    private static func login(_ text: String) throws -> CXFImportedLogin {
        let items = try items(text)
        #expect(items.count == 1)
        return try #require(items.first?.logins.first)
    }

    @Test("Apple Passwords: byte order mark, CRLF, a quoted note of several lines and an otpauth link")
    func applePasswords() throws {
        let login = try Self.login(
            "\u{FEFF}Title,URL,Username,Password,Notes,OTPAuth\r\n"
                + "Example,https://example.com/,alice,\" p,\"\"q\"\" \",\"one\r\ntwo, \"\"three\"\"\",\(Self.link)\r\n")
        #expect(login.title == "Example")
        #expect(login.origins == ["https://example.com"])
        #expect(login.username == "alice")
        #expect(login.password == " p,\"q\" ")
        #expect(login.notes == "one\r\ntwo, \"three\"")
        #expect(login.totp == VaultTOTPConfiguration(otpauthURI: Self.link))
        #expect(login.totp?.digits == 8)
    }

    @Test("Chrome: a site without a scheme becomes HTTPS, and rows with nothing in them are skipped")
    func chrome() throws {
        let items = try Self.items(
            "name,url,username,password,note\n\n"
                + "Example,example.com,alice,first,\n,,,,\n,http://192.168.1.1:8080/login,admin,second,\n"
                + ",10.0.0.1:8443,admin,third,")
        #expect(
            items.map { $0.logins.first?.origins } == [
                ["https://example.com"], ["http://192.168.1.1:8080"], ["https://10.0.0.1:8443"],
            ])
        #expect(items.map { $0.logins.first?.password } == ["first", "second", "third"])
        #expect(items.map(\.title) == ["Example", "192.168.1.1", "10.0.0.1"])
    }

    @Test("Bitwarden: several websites, a bare code secret, and a secure note that stays behind")
    func bitwarden() throws {
        let items = try Self.items(
            "folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp\r"
                + ",,login,Example,,,0,\"https://a.example/x,y.example,https://b.example,c.example\",alice,p,"
                + "jbsw y3dp ehpk 3pxp\r"
                + ",,note,Door,1234,,0,,,,\r")
        let login = try #require(items.first?.logins.first)
        #expect(login.origins == ["https://a.example", "https://b.example", "https://c.example"])
        #expect(login.username == "alice")
        #expect(login.password == "p")
        #expect(login.totp?.secret == VaultTOTPConfiguration.decodeBase32("JBSWY3DPEHPK3PXP"))
        #expect(items.last?.logins.isEmpty == true)
        #expect(items.last?.omissions == [.noteOnly])
    }

    @Test("Anything but a web address is no website, and the rest of the file still imports")
    func unsafeWebsites() throws {
        let items = try Self.items(
            """
            url,username,password,otp
            javascript:alert(1),alice,p,
            file:///etc/passwd,alice,p,
            not a site.example,alice,p,
            https://a.example,alice,p,steam://ABC
            https://a.example,alice,,
            """)
        #expect(
            items.map(\.omissions) == [[.noWebsite], [.noWebsite], [.noWebsite], [.unsupportedCode], [.noPassword]])
        #expect(items.map(\.logins.count) == [0, 0, 0, 1, 0])
    }

    @Test("Only a comma-separated list column splits, so a path never names another website")
    func commaInAPath() throws {
        let login = try Self.login("url,username,password\n\"https://a.example/,https://b.example\",alice,p")
        #expect(login.origins == ["https://a.example"])
    }

    @Test("A file that isn't a whole password export is refused with its reason")
    func refusals() throws {
        #expect(throws: VaultCSVImporter.Failure.missingColumns) { try Self.items("") }
        #expect(throws: VaultCSVImporter.Failure.missingColumns) { try Self.items("date,amount\n2026-01-01,5") }
        #expect(throws: VaultCSVImporter.Failure.damagedRow(3)) {
            try Self.items("url,password\na.example,p\nb.example,\"p\nc.example,p")
        }
        #expect(throws: VaultCSVImporter.Failure.damagedRow(2)) { try Self.items("url,password\na.example,p,q") }
        #expect(throws: VaultCSVImporter.Failure.unreadable) {
            try VaultCSVImporter.decode(Data([0xFF, 0xFE, 0x00]), named: "")
        }
        #expect(throws: VaultCSVImporter.Failure.tooLarge) {
            try VaultCSVImporter.decode(Data(count: VaultCSVImporter.maximumBytes + 1), named: "")
        }
    }
}
