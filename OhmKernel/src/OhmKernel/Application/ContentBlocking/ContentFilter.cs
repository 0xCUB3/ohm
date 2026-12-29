using System.Buffers;
using System.IO.MemoryMappedFiles;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

using OhmKernel.Contracts;

using static OhmKernel.Application.ContentFilterLibrary;

namespace OhmKernel.Application;

/// Filter lists compiled by the `adblock` engine into one immutable filter.
/// A change of lists compiles a new filter; a filter the core saved loads back
/// without compiling, but only into the same library that saved it.
internal sealed class ContentFilter : IDisposable {
    #region Types

    /// What a request fetches, numbered as the library numbers it.
    public enum RequestKind : byte {
        Other = 0,
        Document = 1,
        Subdocument = 2,
        Script = 3,
        Stylesheet = 4,
        Image = 5,
        Font = 6,
        Media = 7,
        XmlHttpRequest = 8,
        WebSocket = 9,
        Ping = 10,
        Object = 11,
        CspReport = 12
    }

    /// A request's HTTP method; `Unknown` matches no `$method` filter.
    public enum RequestMethod : byte {
        Unknown = 0,
        Get = 1,
        Head = 2,
        Post = 3,
        Put = 4,
        Delete = 5,
        Connect = 6,
        Options = 7,
        Patch = 8,
        Other = 9
    }

    /// One network request a page makes, from the document at `SourceUrl`.
    public sealed record Request(string Url, string SourceUrl, RequestKind Kind, RequestMethod Method = RequestMethod.Get);

    /// Offsets in the native converter's UTF-8 answer. Exceptions follow
    /// the blocking rules in every shard, even when the rules are split.
    public sealed record ContentRules(List<Range> Rules, List<Range> Exceptions);

    /// What a page hides by the filter's site rules: selectors to hide, the
    /// generic selectors those rules exempt, whether the site turns generic
    /// hiding off orbitgether, the procedural filters and actions no style
    /// sheet expresses, each as the engine's JSON for a page script to apply,
    /// and the scriptlets to run in the page's own world before its scripts.
    /// A filter that only restyles what a plain selector matches is a style rule
    /// among `StyleRules`, rather than a procedural action.
    public sealed record PageResources(IReadOnlyList<string> HideSelectors, IReadOnlyList<string> Exceptions, bool GenericHide,
        IReadOnlyList<string> ProceduralActions, IReadOnlyList<string> StyleRules, string InjectedScript);

    /// Diagnostic explanation of one network request checked with debug filter
    /// strings kept.
    public sealed record Explanation(string Verdict, bool Matched, bool Important, string? Filter, string? Exception,
        string? Redirect);

    /// A call that uses lists lent to the library.
    private unsafe delegate void LentTexts(Text* texts, nuint count);

    #endregion

    #region Static Variables

    /// The most pages whose resources a filter keeps. A page asks for them as
    /// its document starts, for its scriptlets, and on every later ask for
    /// what its elements hide; a filter never changes, so what it answered
    /// for an address holds as long as the filter does.
    private const int MaxCachedPages = 128;

    #endregion

    #region Variables

    internal FilterHandle Handle { get; }

    /// Whether the filter holds a list the device downloaded, rather than
    /// only Ohm's own rules.
    public bool HoldsLists { get; set; }

    /// The resources of the pages asked about lately, most recent first, and
    /// each one's place among them by address, under `cacheGate`. The
    /// library is asked outside it, so pages never wait on each other's ask.
    private readonly Lock cacheGate = new();
    private readonly Dictionary<string, LinkedListNode<(string Url, PageResources Resources)>> cachedPages =
        new(StringComparer.Ordinal);
    private readonly LinkedList<(string Url, PageResources Resources)> recentPages = new();
    /// The hiding rules every site gets with its own, once asked for.
    private IReadOnlySet<string>? sharedSelectors;
    /// Counts the times the kept pages were let go of, so an answer the
    /// library gave from before is not kept after.
    private long cacheEpoch;
    private int nativeResourceLookups;

    /// How many times the library described a page, for tests.
    internal int NativeResourceLookups => Volatile.Read(ref nativeResourceLookups);

    /// How many pages' resources the filter keeps, for tests.
    internal int CachedPageCount {
        get {
            lock (cacheGate) return cachedPages.Count;
        }
    }

    #endregion

    #region Constructors

    private ContentFilter(FilterHandle handle) {
        Handle = handle;
    }

    #endregion

    #region Actions - Compiling

    /// Compiles `lists`, each a filter list's text Ohm chose, with
    /// `resources`, the scriptlets and redirect resources as adblock-rust's
    /// JSON. Without resources, a filter that blocks only to serve a
    /// replacement resource is left out, so its request is allowed.
    public static ContentFilter Compile(IReadOnlyList<string> lists, string? resources = null) => Compile(lists, [], resources);

    /// Compiles the lists Ohm chose, `chosen`, and the ones the person added
    /// or wrote, `added`, with `resources`. Only the chosen lists may run the
    /// scriptlets uBlock keeps for trusted lists.
    public static unsafe ContentFilter Compile(IReadOnlyList<string> chosen, IReadOnlyList<string> added, string? resources) {
        ArgumentNullException.ThrowIfNull(chosen);
        ArgumentNullException.ThrowIfNull(added);
        RequireCompatibleLibrary();
        FilterHandle handle = null!;
        Lend([.. chosen, .. added], (texts, count) => LendText(resources ?? "", resourceText => {
            Require(ohm_content_filter_build_with_resources(texts, count, (nuint)chosen.Count, resourceText, out handle),
                "compile its lists");
            return 0;
        }));
        return new ContentFilter(handle);
    }

    /// The filter `Save` wrote to the file at `path`, with `resources`, which
    /// a saved filter does not keep, or null without a file or when this
    /// library cannot read it, such as one a previous version saved. Only pass
    /// what the core itself saved: the library trusts its own version's data.
    /// The filter keeps reading the file's pages, so a new filter replaces the
    /// file and never writes into it.
    public static unsafe ContentFilter? Load(string path, string? resources = null) {
        RequireCompatibleLibrary();
        if (new FileInfo(path) is not { Exists: true, Length: > 0 and var length }) return null;
        using var file = MemoryMappedFile.CreateFromFile(path, FileMode.Open, null, 0, MemoryMappedFileAccess.Read);
        using var pages = file.CreateViewAccessor(0, length, MemoryMappedFileAccess.Read);
        byte* bytes = null;
        pages.SafeMemoryMappedViewHandle.AcquirePointer(ref bytes);
        FilterHandle handle;
        int status;
        try {
            (status, handle) = LendText(resources ?? "", resourceText => {
                int result = ohm_content_filter_load_with_resources(bytes, (nuint)length, resourceText, out var loaded);
                return (result, loaded);
            });
        } finally {
            pages.SafeMemoryMappedViewHandle.ReleasePointer();
        }
        if (status == Unreadable) {
            handle.Dispose();
            return null;
        }
        Require(status, "load a saved filter");
        return new ContentFilter(handle);
    }

    /// The filter in the form `Load` reads back.
    public unsafe byte[] Save() {
        Allocation buffer = default;
        Require(ohm_content_filter_save(Handle, &buffer), "save the filter");
        return Take(ref buffer);
    }

    /// Lends the converted JSON to `use` until it has consumed the selected
    /// rules. Neither the answer nor individual rules need managed copies.
    public static unsafe T WithContentRules<T>(IReadOnlyList<string> lists,
        Func<ReadOnlySpan<byte>, ContentRules, T> use, Func<ReadOnlySpan<byte>, bool>? include = null) {
        ArgumentNullException.ThrowIfNull(lists);
        RequireCompatibleLibrary();
        Allocation answer = default;
        Lend(lists, (texts, count) => {
            Allocation buffer = default;
            Require(ohm_content_filter_content_rules(texts, count, &buffer), "convert its lists to content rules");
            answer = buffer;
        });
        return Read(ref answer, json => use(json, ContentRulesIn(json, include)));
    }

    private static ContentRules ContentRulesIn(ReadOnlySpan<byte> json, Func<ReadOnlySpan<byte>, bool>? include) {
        List<Range>? rules = null, exceptions = null;
        var reader = new Utf8JsonReader(json);
        if (!reader.Read() || reader.TokenType != JsonTokenType.StartObject)
            throw new InvalidOperationException("The converted rules are not an object.");
        while (reader.Read() && reader.TokenType == JsonTokenType.PropertyName) {
            var texts = reader.ValueTextEquals("rules"u8) ? rules = []
                : reader.ValueTextEquals("exceptions"u8) ? exceptions = [] : null;
            reader.Read();
            if (texts is null) {
                reader.Skip();
                continue;
            }
            if (reader.TokenType != JsonTokenType.StartArray)
                throw new InvalidOperationException("The converted rules are not a list.");
            while (reader.Read() && reader.TokenType != JsonTokenType.EndArray) {
                int start = (int)reader.TokenStartIndex;
                reader.Skip();
                var range = start..(int)reader.BytesConsumed;
                if (texts == exceptions || include is null || include(json[range])) texts.Add(range);
            }
        }
        RequireEnd(ref reader);
        return rules is not null && exceptions is not null ? new(rules, exceptions)
            : throw new InvalidOperationException("The converted rules lack their rules or exceptions.");
    }

    /// Lends `lists` to the library as UTF-8 texts for the call `use` makes.
    private static unsafe void Lend(IReadOnlyList<string> lists, LentTexts use) {
        var encoded = lists.Select(Encoding.UTF8.GetBytes).ToArray();
        var pins = encoded.Select(bytes => GCHandle.Alloc(bytes, GCHandleType.Pinned)).ToArray();
        try {
            var texts = new Text[encoded.Length];
            for (int index = 0; index < encoded.Length; index++)
                texts[index] = new Text { Bytes = (byte*)pins[index].AddrOfPinnedObject(), Length = (nuint)encoded[index].Length };
            fixed (Text* lent = texts) use(lent, (nuint)texts.Length);
        } finally {
            foreach (var pin in pins) pin.Free();
        }
    }

    #endregion

    #region Actions - Matching

    /// Whether this filter blocks `request`.
    public unsafe bool Blocks(Request request) =>
        CheckRequest(request, (lent, decision) => ohm_content_filter_check(Handle, lent, decision));

    /// Runs a dry-run diagnostic check over `chosen` and `added` lists with
    /// debug filter strings enabled, returning the matching filter rule and
    /// exception if any.
    public static unsafe Explanation Explain(IReadOnlyList<string> chosen, IReadOnlyList<string> added, string? resources,
        Request request) {
        ArgumentNullException.ThrowIfNull(chosen);
        ArgumentNullException.ThrowIfNull(added);
        ArgumentNullException.ThrowIfNull(request);
        RequireCompatibleLibrary();
        var url = Encoding.UTF8.GetBytes(request.Url);
        var source = Encoding.UTF8.GetBytes(request.SourceUrl);
        byte[] json = [];
        Lend([.. chosen, .. added], (texts, count) => LendText(resources ?? "", resourceText => {
            fixed (byte* urlBytes = url)
            fixed (byte* sourceBytes = source) {
                var lent = new ContentFilterLibrary.Request {
                    Url = new Text { Bytes = urlBytes, Length = (nuint)url.Length },
                    SourceUrl = new Text { Bytes = sourceBytes, Length = (nuint)source.Length },
                    Kind = (byte)request.Kind,
                    Method = (byte)request.Method
                };
                Allocation buffer = default;
                Require(ohm_content_filter_explain(texts, count, (nuint)chosen.Count, resourceText, &lent, &buffer),
                    "explain a request");
                json = Take(ref buffer);
            }
            return 0;
        }));
        return ExplanationIn(json);
    }

    private static Explanation ExplanationIn(ReadOnlySpan<byte> json) {
        string? verdict = null, filter = null, exception = null, redirect = null;
        bool matched = false, important = false;
        var reader = new Utf8JsonReader(json);
        if (!reader.Read() || reader.TokenType != JsonTokenType.StartObject)
            throw new InvalidOperationException("The filter explanation is not an object.");
        while (reader.Read() && reader.TokenType == JsonTokenType.PropertyName) {
            if (reader.ValueTextEquals("verdict"u8)) verdict = reader.Read() ? reader.GetString() : null;
            else if (reader.ValueTextEquals("matched"u8)) matched = reader.Read() && reader.GetBoolean();
            else if (reader.ValueTextEquals("important"u8)) important = reader.Read() && reader.GetBoolean();
            else if (reader.ValueTextEquals("filter"u8)) filter = reader.Read() && reader.TokenType == JsonTokenType.String ? reader.GetString() : null;
            else if (reader.ValueTextEquals("exception"u8)) exception = reader.Read() && reader.TokenType == JsonTokenType.String ? reader.GetString() : null;
            else if (reader.ValueTextEquals("redirect"u8)) redirect = reader.Read() && reader.TokenType == JsonTokenType.String ? reader.GetString() : null;
            else {
                reader.Read();
                reader.Skip();
            }
        }
        RequireEnd(ref reader);
        return new(verdict ?? "allow", matched, important, filter, exception, redirect);
    }

    #endregion

    #region Actions - Hiding

    /// The style rules the lists write for the site at `url` alone.
    public IReadOnlyList<string> SiteRules(string url) {
        sharedSelectors ??= DescribedPage(NoSite).HideSelectors.ToHashSet(StringComparer.Ordinal);
        var page = ResourcesFor(url);
        return [.. page.HideSelectors.Where(selector => !sharedSelectors.Contains(selector)).Select(HidingRule), .. page.StyleRules];
    }

    /// The style rule that hides what `selector` matches.
    public static string HidingRule(string selector) => selector + "{display:none!important}";

    /// The style rule the procedural filter `action` amounts to, when it only
    /// restyles what a plain selector matches, or null.
    private static string? StyleRule(string action) {
        if (!action.Contains("\"style\"", StringComparison.Ordinal)) return null;
        var filter = JsonNode.Parse(action)!;
        return filter["action"]?["type"]?.GetValue<string>() == "style" && filter["selector"]?.AsArray() is [{ } only]
            && only["type"]?.GetValue<string>() == "css-selector"
            ? $"{only["arg"]!.GetValue<string>()}{{{filter["action"]!["arg"]!.GetValue<string>()}}}" : null;
    }

    /// An address no list names, which gets only what every site does.
    private const string NoSite = "https://site.invalid/";

    /// What a page at `url` hides by the filter's site rules: from the
    /// pages the filter answered lately, or from the library.
    public PageResources ResourcesFor(string url) {
        ArgumentNullException.ThrowIfNull(url);
        long epoch;
        lock (cacheGate) {
            if (Recent(url) is { } cached) return cached;
            epoch = cacheEpoch;
        }
        Interlocked.Increment(ref nativeResourceLookups);
        var resources = DescribedPage(url);
        lock (cacheGate) {
            // Another ask for the page may have kept it meanwhile, and
            // memory pressure or disposal may have let go of the pages.
            if (Recent(url) is { } kept) return kept;
            if (epoch != cacheEpoch) return resources;
            cachedPages[url] = recentPages.AddFirst((url, resources));
            if (cachedPages.Count > MaxCachedPages) {
                cachedPages.Remove(recentPages.Last!.Value.Url);
                recentPages.RemoveLast();
            }
        }
        return resources;
    }

    /// The resources kept for `url`, made the most recent, or null. The
    /// caller holds `cacheGate`.
    private PageResources? Recent(string url) {
        if (!cachedPages.TryGetValue(url, out var node)) return null;
        recentPages.Remove(node);
        recentPages.AddFirst(node);
        return node.Value.Resources;
    }

    /// What the library answers for a page at `url`.
    private unsafe PageResources DescribedPage(string url) {
        return LendText(url, text => {
            Allocation buffer = default;
            Require(ohm_content_filter_page_resources(Handle, text, &buffer), "describe a page");
            return Read(ref buffer, PageResourcesIn);
        });
    }

    /// The page resources the library's `json` describes, read without a
    /// document, which would rent from the shared array pool.
    private static PageResources PageResourcesIn(ReadOnlySpan<byte> json) {
        IReadOnlyList<string>? hide = null, exceptions = null, procedural = null;
        bool? genericHide = null;
        string? injected = null;
        var reader = new Utf8JsonReader(json);
        if (!reader.Read() || reader.TokenType != JsonTokenType.StartObject)
            throw new InvalidOperationException("The page's resources are not an object.");
        while (reader.Read() && reader.TokenType == JsonTokenType.PropertyName) {
            if (reader.ValueTextEquals("hide_selectors"u8)) hide = StringsAfter(ref reader);
            else if (reader.ValueTextEquals("exceptions"u8)) exceptions = StringsAfter(ref reader);
            else if (reader.ValueTextEquals("procedural_actions"u8)) procedural = StringsAfter(ref reader);
            else if (reader.ValueTextEquals("generichide"u8)) genericHide = reader.Read() && reader.GetBoolean();
            else if (reader.ValueTextEquals("injected_script"u8)) injected = reader.Read() ? reader.GetString() ?? "" : null;
            else {
                reader.Read();
                reader.Skip();
            }
        }
        RequireEnd(ref reader);
        if (hide is null || exceptions is null || procedural is null || genericHide is not { } generic || injected is null)
            throw new InvalidOperationException("The page's resources lack a member.");
        List<string> actions = [], styles = [];
        foreach (var action in procedural) {
            if (StyleRule(action) is { } style) styles.Add(style);
            else actions.Add(action);
        }
        return new(hide, exceptions, generic, actions, styles, injected);
    }

    /// The generic hide selectors for a page that shows `classes` and `ids`,
    /// leaving out what the page's `exceptions` exempt. The query is written
    /// and the answer read as UTF-8, with no document between.
    public unsafe IReadOnlyList<string> HiddenSelectors(IEnumerable<string> classes, IEnumerable<string> ids,
        IEnumerable<string> exceptions) {
        var query = new ArrayBufferWriter<byte>();
        using (var writer = new Utf8JsonWriter(query)) {
            writer.WriteStartObject();
            WriteStrings(writer, "classes"u8, classes);
            WriteStrings(writer, "ids"u8, ids);
            WriteStrings(writer, "exceptions"u8, exceptions);
            writer.WriteEndObject();
        }
        byte[] json;
        fixed (byte* bytes = query.WrittenSpan) {
            Allocation buffer = default;
            Require(ohm_content_filter_hidden_selectors(Handle, new Text { Bytes = bytes, Length = (nuint)query.WrittenCount },
                &buffer), "find a page's hidden selectors");
            json = Take(ref buffer);
        }
        var reader = new Utf8JsonReader(json);
        var selectors = StringsAfter(ref reader);
        RequireEnd(ref reader);
        return selectors;
    }

    /// The array of strings the reader's next token starts.
    private static List<string> StringsAfter(ref Utf8JsonReader reader) {
        if (!reader.Read() || reader.TokenType != JsonTokenType.StartArray)
            throw new InvalidOperationException("The content filter answered no list.");
        var strings = new List<string>();
        while (reader.Read() && reader.TokenType != JsonTokenType.EndArray) strings.Add(reader.GetString() ?? "");
        return strings;
    }

    /// What keeps lines of `text` from being used, one problem a line at most.
    public static unsafe IReadOnlyList<FilterProblem> ProblemsIn(string text) {
        RequireCompatibleLibrary();
        var json = LendText(text, lent => {
            Allocation buffer = default;
            Require(ohm_content_filter_problems(lent, &buffer), "check filters");
            return Take(ref buffer);
        });
        return [.. JsonNode.Parse(json)!.AsArray().Select(problem =>
            new FilterProblem(problem!["line"]!.GetValue<int>(), FilterProblemKind.Named(problem["kind"]!.GetValue<string>())))];
    }

    /// Requires the reader to have read the whole answer: anything after its
    /// one value is refused, as a document would refuse it.
    private static void RequireEnd(ref Utf8JsonReader reader) {
        try {
            if (!reader.Read()) return;
        } catch (JsonException) {
        }
        throw new InvalidOperationException("The content filter answered more than one value.");
    }

    private static void WriteStrings(Utf8JsonWriter writer, ReadOnlySpan<byte> name, IEnumerable<string> strings) {
        writer.WriteStartArray(name);
        foreach (var value in strings) writer.WriteStringValue(value);
        writer.WriteEndArray();
    }

    #endregion

    #region Mutators

    /// Forgets the pages' resources the filter kept; the next ask for each
    /// asks the library again.
    public void ClearCaches() {
        lock (cacheGate) {
            cacheEpoch++;
            cachedPages.Clear();
            recentPages.Clear();
        }
    }

    /// Lets go of this retention and of the pages' resources it kept; a slot
    /// that holds the filter keeps its own.
    public void Dispose() {
        ClearCaches();
        Handle.Dispose();
    }

    #endregion
}
