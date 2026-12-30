import Foundation
import OhmCore
import Testing

@Suite("PublicWebContent SSRF & HTML extraction")
struct PublicWebContentTests {
    @Test("Blocks private, loopback, link-local, CGNAT, obfuscated, and IPv4-mapped IPv6 hosts")
    func blocksNonPublicHosts() {
        let blocked: [String?] = [
            nil, "", "   ",
            "localhost", "localhost.", "sub.localhost", "printer.local", "service.internal", "intranet",
            "0.0.0.0", "0.1.2.3",
            "127.0.0.1", "127.255.255.254",
            "10.0.0.1", "10.255.255.255",
            "172.16.0.1", "172.20.10.5", "172.31.255.254",
            "192.168.0.1", "192.168.255.254",
            "169.254.169.254", "169.254.0.1",
            "100.64.0.1", "100.127.255.254",
            "192.0.2.1", "198.18.0.1", "224.0.0.1", "255.255.255.255",
            "2130706433", "0x7f000001", "0177.0.0.1",
            "::", "::1", "[::1]", "fe80::1", "fe80::1%en0", "fc00::1", "fd12:3456::1", "ff02::1", "2001:db8::1",
            "::ffff:127.0.0.1", "::ffff:172.16.0.1", "::ffff:169.254.169.254", "::ffff:10.0.0.1",
            "::ffff:192.168.1.1", "::ffff:0.0.0.0", "::ffff:100.64.0.1", "64:ff9b::127.0.0.1", "not:valid:ipv6",
        ]
        for host in blocked {
            #expect(!PublicWebContent.isPublicWebHost(host), "Expected blocked host: \(String(describing: host))")
        }
    }

    @Test("Allows globally routable domain names and public IP addresses")
    func allowsPublicHosts() {
        let allowed = [
            "example.com", "www.apple.com", "172.15.255.255", "172.32.0.1", "100.63.255.255", "100.128.0.1",
            "93.184.216.34", "1.1.1.1", "2606:2800:220:1:248:1893:25c8:1946", "::ffff:93.184.216.34",
        ]
        for host in allowed {
            #expect(PublicWebContent.isPublicWebHost(host), "Expected allowed host: \(host)")
        }
    }

    @Test func entitiesDecodeOnceInAnyOrder() {
        #expect(
            PublicWebContent.decodeHTMLEntities("A &amp;lt; B &#x2013; 5&nbsp;GB &unknown; &#0;")
                == "A &lt; B – 5 GB &unknown; &#0;")
    }

    @Test("Extracts DuckDuckGo hits and strips scripts from HTML")
    func parsesSearchAndReadableText() {
        let html = """
            <table>
              <tr><td><a class="result-link" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fexample.com%2Fdoc%3Fa%3D1&amp;rut=x">Example &amp; Docs</a></td></tr>
              <tr><td class="result-snippet">Fast <b>summary</b> text &nbsp;here.</td></tr>
              <tr><td><a class="result-link" href="https://duckduckgo.com/y.js?ad_domain=spam.test">Ad</a></td></tr>
            </table>
            """
        let hits = PublicWebContent.parseDuckDuckGoHits(html: html, limit: 5)
        #expect(hits.count == 1)
        #expect(hits[0].url == "https://example.com/doc?a=1")
        #expect(hits[0].title == "Example & Docs")
        #expect(hits[0].snippet == "Fast summary text here.")

        let page = "<script>alert(1)</script><style>.x{}</style><p>Hello &lt;world&gt;</p>"
        #expect(PublicWebContent.extractReadableText(from: page) == "Hello <world>")
    }
}
