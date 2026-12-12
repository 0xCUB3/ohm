using System.Text;

using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

/// Checks decoding and whole-body validation at the provider boundary.
public sealed class ParseOpenSearchSuggestionsTests {
    #region Actions - Parsing

    /// Keeps only the strings from the provider list, including duplicates and blanks.
    [Fact]
    public void KeepsStringsInOrder() =>
        Assert.Equal(["a", "", "a", "b"], Parse(Encoding.UTF8.GetBytes("""["q",["a",null,"",{},["nested"],"a","b"],["ignored"]]""")));

    /// A bad response cannot contribute even the strings read before the error.
    [Theory]
    [InlineData("""{"q":["a"]}""")]
    [InlineData("""["q","a"]""")]
    [InlineData("""["q",["a"],""")]
    [InlineData("""["q",["a"]] false""")]
    [InlineData("""["q",["a"],{"\uD800":0}]""")]
    [InlineData("""["q",["a","\uDC00"]]""")]
    public void RejectsTheWholeInvalidReply(string body) => Assert.Empty(Parse(Encoding.UTF8.GetBytes(body)));

    /// Marked Unicode replies and unmarked wide JSON prefixes decode alike.
    [Fact]
    public void ReadsUnicodeReplyEncodings() {
        foreach (var encoding in new[] { Encoding.UTF8, Encoding.Unicode, Encoding.BigEndianUnicode, Encoding.UTF32, new UTF32Encoding(true, true) }) {
            var encoded = encoding.GetBytes(""" ["q",["café","🐦"]]""");
            Assert.Equal(["café", "🐦"], Parse([.. encoding.GetPreamble(), .. encoded]));
            Assert.Equal(["café", "🐦"], Parse(encoded));
        }
        Assert.Empty(Parse([.. Encoding.UTF8.GetBytes("""["q",["a"],""" + "\""), 0xff, (byte)'"', (byte)']']));
    }

    /// The byte cap applies to the original reply and the string cap keeps provider order.
    [Fact]
    public void BoundsBytesAndStrings() {
        var body = Encoding.UTF8.GetBytes("""["q",["a"]]""".PadRight(65536));
        Assert.Equal(["a"], Parse(body));
        Assert.Empty(Parse([.. body, (byte)' ']));
        var strings = Enumerable.Range(0, 22).Select(number => number.ToString()).ToArray();
        var list = string.Join(',', strings.Select(value => $"\"{value}\""));
        Assert.Equal(strings.Take(20), Parse(Encoding.UTF8.GetBytes($"""["q",[{list}]]""")));
    }

    /// Asks the standalone parser with raw bytes.
    private static IReadOnlyList<string> Parse(byte[] body) =>
        new ParseOpenSearchSuggestions(body).AnswerWithoutApp(new StandaloneContext(DateTimeOffset.UnixEpoch)).Suggestions;

    #endregion
}
