using System.Text;
using System.Text.Json;

using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// Parses provider suggestions without reading state or making a request.
/// `Body`: The raw response bytes, including any byte-order mark.
public sealed record ParseOpenSearchSuggestions(byte[] Body) : StandaloneQuery<PaletteParsedSuggestions> {
    #region Static Variables

    /// The largest reply the palette accepts, measured before decoding.
    private const int MaximumBytes = 64 * 1024;

    /// How many strings the palette keeps in provider order.
    private const int MaximumSuggestions = 20;

    /// Replies use two arrays with optional metadata. Leave room for nested metadata while bounding the parser stack.
    private const int MaximumDepth = 32;

    /// Strict Unicode decoders for the formats the provider can send.
    private static readonly Encoding Utf8 = new UTF8Encoding(false, true);
    /// Little-endian UTF-16.
    private static readonly Encoding Utf16Little = new UnicodeEncoding(false, false, true);
    /// Big-endian UTF-16.
    private static readonly Encoding Utf16Big = new UnicodeEncoding(true, false, true);
    /// Little-endian UTF-32.
    private static readonly Encoding Utf32Little = new UTF32Encoding(false, false, true);
    /// Big-endian UTF-32.
    private static readonly Encoding Utf32Big = new UTF32Encoding(true, false, true);

    #endregion

    #region Actions - Parsing

    /// Reads the provider's second array and validates every token before returning any suggestion.
    internal override PaletteParsedSuggestions Answer(StandaloneContext context) {
        if (Body is null || Body.Length > MaximumBytes) return new([]);
        try {
            var (encoding, markLength) = EncodingOf(Body);
            var bytes = Utf8.GetBytes(encoding.GetString(Body.AsSpan(markLength)));
            var reader = new Utf8JsonReader(bytes, new JsonReaderOptions { MaxDepth = MaximumDepth });
            if (!reader.Read() || reader.TokenType != JsonTokenType.StartArray) return new([]);
            List<string> suggestions = [];
            int rootIndex = 0;
            bool hasSuggestionList = false;
            while (reader.Read()) {
                if (reader.CurrentDepth == 1 && BeginsValue(reader.TokenType)) {
                    if (rootIndex == 1) hasSuggestionList = reader.TokenType == JsonTokenType.StartArray;
                    rootIndex++;
                }
                if (reader.TokenType != JsonTokenType.String && reader.TokenType != JsonTokenType.PropertyName) continue;
                string value = reader.GetString()!;
                if (hasSuggestionList && rootIndex == 2 && reader.CurrentDepth == 2
                    && reader.TokenType == JsonTokenType.String && suggestions.Count < MaximumSuggestions)
                    suggestions.Add(value);
            }
            return new(hasSuggestionList ? suggestions : []);
        } catch (JsonException) {
            return new([]);
        } catch (DecoderFallbackException) {
            return new([]);
        } catch (InvalidOperationException) {
            // The JSON reader uses this for an unpaired escaped surrogate.
            return new([]);
        }
    }

    /// Whether the token starts an array element.
    private static bool BeginsValue(JsonTokenType token) => token != JsonTokenType.EndArray && token != JsonTokenType.EndObject;

    /// Finds a byte-order mark or the first ASCII JSON unit in a Unicode encoding.
    private static (Encoding Encoding, int MarkLength) EncodingOf(ReadOnlySpan<byte> bytes) {
        if (bytes.StartsWith(new byte[] { 0xff, 0xfe, 0, 0 })) return (Utf32Little, 4);
        if (bytes.StartsWith(new byte[] { 0, 0, 0xfe, 0xff })) return (Utf32Big, 4);
        if (bytes.StartsWith(new byte[] { 0xef, 0xbb, 0xbf })) return (Utf8, 3);
        if (bytes.StartsWith(new byte[] { 0xff, 0xfe })) return (Utf16Little, 2);
        if (bytes.StartsWith(new byte[] { 0xfe, 0xff })) return (Utf16Big, 2);
        if (bytes is [not 0, 0, 0, 0, ..]) return (Utf32Little, 0);
        if (bytes is [0, 0, 0, not 0, ..]) return (Utf32Big, 0);
        if (bytes is [not 0, 0, ..]) return (Utf16Little, 0);
        if (bytes is [0, not 0, ..]) return (Utf16Big, 0);
        return (Utf8, 0);
    }

    #endregion
}
