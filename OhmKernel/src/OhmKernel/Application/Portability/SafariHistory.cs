using System.Text.Json;

using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

/// All Safari profiles share one history allowance. Keep only the newest
/// visits while reading them, regardless of file or visit order.
internal sealed class SafariHistory {
    #region Static Variables

    public const int HeaderBytes = 16 * 1024;
    private const int MaximumVisitBytes = 1024 * 1024;

    #endregion

    #region Variables

    private readonly PriorityQueue<BrowserDataHistoryEntry, DateTimeOffset> newest = new();

    public bool IsCut { get; private set; }
    /// The same page may appear in several profiles. Cap the total as
    /// well as individual counts before materializing the Space.
    public IReadOnlyList<BrowserDataHistoryEntry> Entries => [.. newest.UnorderedItems
        .GroupBy(item => item.Element.Url, item => item.Element, StringComparer.Ordinal)
        .Select(group => group.MaxBy(entry => entry.LastVisitedAt)! with {
            FirstVisitedAt = group.Min(entry => entry.FirstVisitedAt),
            VisitCount = (int)Math.Min(group.Sum(entry => (long)entry.VisitCount), BrowserDataHistoryEntry.MaximumVisitCount)
        })];

    #endregion

    #region Actions - Recognition

    /// Stop at the data type, before any unrelated payload. Null requests
    /// more header bytes, up to HeaderBytes.
    public static bool? Recognizes(ReadOnlySpan<byte> prefix) {
        var reader = new Utf8JsonReader(prefix, isFinalBlock: false, state: default);
        if (!reader.Read()) return null;
        if (reader.TokenType != JsonTokenType.StartObject) return false;
        if (!reader.Read()) return null;
        if (reader.TokenType != JsonTokenType.PropertyName || !reader.ValueTextEquals("metadata"u8)) return false;
        if (!reader.Read()) return null;
        if (reader.TokenType != JsonTokenType.StartObject) return false;
        while (reader.Read()) {
            if (reader.TokenType != JsonTokenType.PropertyName) return false;
            if (reader.ValueTextEquals("data_type"u8)) {
                if (!reader.Read()) return null;
                return reader.TokenType == JsonTokenType.String && reader.ValueTextEquals("history"u8);
            }
            if (!reader.TrySkip()) return null;
        }
        return null;
    }

    #endregion

    #region Actions - Reading

    public void Read(byte[] contents) {
        // Validate the file before adding any visits to the shared queue.
        var reader = new Utf8JsonReader(contents);
        if (!reader.Read() || reader.TokenType != JsonTokenType.StartObject) throw new InvalidDataException();
        var document = reader;
        document.Skip();
        if (document.Read()) throw new InvalidDataException();
        while (reader.Read()) {
            if (reader.TokenType != JsonTokenType.PropertyName) continue;
            if (!reader.ValueTextEquals("history"u8)) {
                reader.Skip();
                continue;
            }
            if (!reader.Read() || reader.TokenType != JsonTokenType.StartArray) break;
            ReadVisits(contents, ref reader);
            return;
        }
        throw new InvalidDataException();
    }

    private void ReadVisits(byte[] contents, ref Utf8JsonReader reader) {
        while (reader.Read() && reader.TokenType != JsonTokenType.EndArray) {
            int start = (int)reader.TokenStartIndex;
            reader.Skip();
            int length = (int)reader.BytesConsumed - start;
            if (length > MaximumVisitBytes) {
                IsCut = true;
                continue;
            }
            using var item = ImportJson.Parse(contents.AsMemory(start, length));
            if (Visit(item?.RootElement) is not { } visit) continue;
            newest.Enqueue(visit, visit.LastVisitedAt);
            if (newest.Count <= HistoryEntryState.MaximumEntries) continue;
            newest.Dequeue();
            IsCut = true;
        }
    }

    private static BrowserDataHistoryEntry? Visit(JsonElement? visit) {
        var time = ImportJson.Member(visit, "time_usec");
        double? micros = time is { ValueKind: JsonValueKind.Number } ? ImportJson.Number(time)
            : Text(time) is { } text ? ImportJson.SpelledNumber(text) : null;
        if (micros is not > 0 || ImportDate.FromUnixSeconds(micros.Value / 1_000_000) is not { } date) return null;
        if (ImportAddress.Read(Text(ImportJson.Member(visit, "url")), removesFragment: true) is not { } address) return null;
        var title = ImportText.Bounded(Text(ImportJson.Member(visit, "title")), address.Host, BrowserTab.MaximumTitleLength);
        double count = ImportJson.Number(ImportJson.Member(visit, "visits_count")) ?? 1;
        int visits = (int)Math.Clamp(count, 1, BrowserDataHistoryEntry.MaximumVisitCount);
        return title is null ? null : new(address.Spelling, title, date, date, visits);
    }

    /// A lone surrogate makes GetString fail. Treat just that field as missing.
    private static string? Text(JsonElement? field) {
        try {
            return ImportJson.Text(field);
        } catch (InvalidOperationException) {
            return null;
        }
    }

    #endregion
}
