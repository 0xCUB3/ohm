using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

/// How an address field shows an address, which every platform reads from the
/// core: each expectation is what the Mac's `BrowserAddressPresentation`
/// showed for the same spelling, run on macOS over Foundation's
/// `URLComponents`.
public sealed partial class BrowserContractsTests {
    [Theory]
    // An empty address shows nothing of its own, so the field shows its
    // prompt; text that names no host shows whole.
    [InlineData("", null, null)]
    [InlineData("hello world", "hello world", null)]
    [InlineData("about:blank", "about:blank", null)]
    [InlineData("mailto:a@b.com", "mailto:a@b.com", null)]
    [InlineData("file:///Users/a/b.txt", "file:///Users/a/b.txt", null)]
    // A leading www goes, a lone slash shows nothing, and escapes that spell
    // UTF-8 show decoded wherever they are.
    [InlineData("https://www.example.com/", "example.com", null)]
    [InlineData("https://example.com/a%20b", "example.com", "/a b")]
    [InlineData("https://example.com/p#frag%20x", "example.com", "/p#frag x")]
    [InlineData("https://example.com/search?q=caf%C3%A9", "example.com", "/search?q=café")]
    [InlineData("https://example.com/%E9", "example.com", "/%E9")]
    [InlineData("http://localhost:8080/", "localhost:8080", null)]
    // The host keeps its case and the port it spells; an international name
    // shows decoded; dot segments stay; an authority without a scheme counts.
    [InlineData("https://WWW.Example.COM:443/a%20b?x=%2F#x", "Example.COM:443", "/a b?x=/#x")]
    [InlineData("https://bücher.example/é", "bücher.example", "/é")]
    [InlineData("https://xn--bcher-kva.example/a", "bücher.example", "/a")]
    [InlineData("https://example.org/a/../b", "example.org", "/a/../b")]
    [InlineData("//www.example.org/p", "example.org", "/p")]
    [InlineData("https://[::1]:443/", "[::1]:443", null)]
    // User information never shows, an empty port is none, a bracketed
    // literal keeps its port, and a `%` that starts no escape keeps the route
    // as spelled.
    [InlineData("https://user:pass@www.example.com/x", "example.com", "/x")]
    [InlineData("https://example.com:/x", "example.com", "/x")]
    [InlineData("http://[2001:db8::1]:8080/p", "[2001:db8::1]:8080", "/p")]
    [InlineData("https://example.com/a%zz", "example.com", "/a%zz")]
    // A part holding what an address cannot shows its escapes as spelled; a
    // route whose escapes are not UTF-8 shows escaped.
    [InlineData("https://example.com/é%E9", "example.com", "/é%E9")]
    [InlineData("https://example.com/a%20b%E9", "example.com", "/a%20b%E9")]
    // A port shows as a number, an encoded name shows in lowercase Unicode, a
    // malformed host or port shows whole, and any scheme with an authority
    // shows its host.
    [InlineData("https://example.com:0080/", "example.com:80", null)]
    [InlineData("https://EXAMPLE.xn--bcher-kva.example/", "example.bücher.example", null)]
    [InlineData("https://ex%41mple.com/", "exAmple.com", null)]
    [InlineData("https://xn--zz.example/", "https://xn--zz.example/", null)]
    [InlineData("https://example.com:abc/", "https://example.com:abc/", null)]
    [InlineData("ohm://settings/general", "settings", "/general")]
    public void AnAddressShowsAsTheMacAddressFieldShowsIt(string spelling, string? domain, string? route) =>
        Assert.Equal(domain is null ? null : new AddressLines(domain, route), new WebAddress(spelling).Display());
}
