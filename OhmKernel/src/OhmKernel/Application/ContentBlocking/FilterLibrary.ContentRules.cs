using System.IO.Compression;
using System.Text;
using System.Text.Json;

using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

/// WebKit content rule conversion and caching for `FilterLibrary`.
internal sealed partial class FilterLibrary {
    #region Actions - Content rules

    /// The content rule lists a page that blocks applies now. The first call
    /// finds the rules a previous launch converted, or starts converting; the
    /// ones converted last then hold until the new ones are ready.
    public ContentRuleListSet Rules() {
        lock (gate) if (publishedKey is not null) return published;
        RebuildRules();
        lock (gate) return published;
    }

    /// The source of the compiled list `identifier`, which the current or a
    /// recent set names. Throws `Rejected` for one the core no longer holds.
    public ContentRuleList Source(string identifier) {
        ArgumentNullException.ThrowIfNull(identifier);
        if (folder is null) {
            (byte[] Compressed, int Characters) held;
            lock (gate) {
                if (!heldSources.TryGetValue(identifier, out held)) throw new Rejected(new ContentRuleListUnavailable(identifier));
            }
            using var memory = new MemoryStream(held.Compressed, writable: false);
            using var source = new BrotliStream(memory, CompressionMode.Decompress);
            using var reader = new StreamReader(source, Encoding.UTF8, detectEncodingFromByteOrderMarks: false, bufferSize: 65536);
            // Decode into the answer itself, without a second copy in a string builder.
            string text = string.Create(held.Characters, reader, static (chars, input) => {
                if (input.ReadBlock(chars) != chars.Length || input.Read() != -1)
                    throw new InvalidDataException("The cached rule list changed length.");
            });
            return new(identifier, Path: null, text);
        }
        string path = RulesPath(identifier);
        return File.Exists(path) ? new(identifier, path, Source: null)
            : throw new Rejected(new ContentRuleListUnavailable(identifier));
    }

    /// Brings every output up to date with the lists: the content rules, and
    /// the compiled filters once an engine or a page has asked for them.
    private void Rebuild() {
        RebuildRules();
        RebuildEngine();
    }

    /// Converts the lists again unless their rules are the ones in force: at
    /// once from what an earlier conversion stored, or on a worker. A stopped
    /// library converts nothing.
    private void RebuildRules() {
        bool restored = false;
        lock (engineLoadGate) {
            var chosen = preferences();
            lock (gate) {
                if (stopped) return;
                var inputs = Inputs(chosen);
                long writes = copyWrites;
                string key = RulesKey(inputs);
                if (key == publishedKey) return;
                if (StoredRules(key) is { } stored) {
                    Publish(key, stored);
                    restored = true;
                } else if (buildingKey is not null) {
                    rebuildWanted = true;
                    return;
                } else {
                    // Until they are converted, the rules converted last hold.
                    if (published.Identifiers.Count == 0 && LastStoredRules() is { } last) published = last;
                    buildingKey = key;
                    StartWorker(() => Build(key, inputs, chosen.CustomFilters, writes));
                }
            }
        }
        if (restored) AnnouncePublishedRules();
    }

    /// Announces the rule set currently in force under `announceGate` so two
    /// publications can never reach the platform out of order.
    private void AnnouncePublishedRules() {
        lock (announceGate) {
            ContentRuleListSet current;
            lock (gate) current = published;
            announce(new ContentRuleListsChanged(current));
        }
    }

    /// The lists in force that the device holds a copy of, with their digests,
    /// and the person's own filters. The caller holds the lock.
    private List<Input> Inputs(FilterPreferences chosen) {
        var inputs = new List<Input>();
        foreach (var source in Lists(chosen))
            if (copies.GetValueOrDefault(source.Name)?.Digest is { } digest) inputs.Add(new(source.Name, digest, ScopeOf(source.Id, chosen)));
        if (chosen.CustomFilters.Length > 0) inputs.Add(new(CustomFiltersName, Digest(chosen.CustomFilters)));
        return inputs;
    }

    /// Resolve each list as it is read so a compile need not keep all the
    /// original texts alongside the resolved ones. Null once the device no
    /// longer holds any of them as its digest names it, as when a download
    /// replaced a copy, even with the same one again, while it was read: a
    /// compile never keeps one copy's text under another's key. A copy the
    /// device lacks with no write since `writes` is discarded.
    private List<(string Name, string Text)>? InputTexts(IReadOnlyList<Input> inputs,
        string customFilters, long writes, IReadOnlySet<string> activeConditions) {
        var texts = new List<(string Name, string Text)>();
        foreach (var (name, digest, scope) in inputs) {
            if (name == ResourcesName) continue;
            string? text = name != CustomFiltersName ? VerifiedText(name, digest, writes)
                : Digest(customFilters) == digest ? customFilters : null;
            if (text is null) return null;
            texts.Add((name, new FilterListText(text, scope).Resolved(activeConditions)));
        }
        return texts;
    }

    /// Whether a compile that found its inputs gone, `stale`, runs again:
    /// only once a copy was written, removed or discarded since it began, at
    /// `writes`, so the lists then name what the device holds, and one it
    /// cannot read never compiles in a loop. The caller holds the lock.
    private bool RereadsStale(bool stale, long writes) => stale && copyWrites != writes && !stopped;

    /// Converts `inputs` and Ohm's baseline into content rule lists, keeps
    /// them, and puts them in force. A failure leaves the rules in force, as
    /// does a copy that changed while it was read, whose rules are never kept
    /// under the key of the one before; the lists convert again then.
    private void Build(string key, IReadOnlyList<Input> inputs, string customFilters, long writes) {
        ContentRuleListSet? built = null;
        bool stale = false, again;
        try {
            if (InputTexts(inputs, customFilters, writes, conditions) is { } texts) built = Converted(key, texts);
            else stale = true;
        } catch (Exception error) when (IsBuildFailure(error)) {
            // The lists keep their copies; the next change converts them again.
        } finally {
            lock (engineLoadGate) {
                var chosen = preferences();
                lock (gate) {
                    buildingKey = null;
                    again = rebuildWanted || RereadsStale(stale, writes);
                    rebuildWanted = false;
                    // Rules for lists no longer wanted are not put in force; the
                    // wanted ones are converted, or restored, next.
                    if (built is not null && key == RulesKey(Inputs(chosen))) {
                        Publish(key, built);
                        SaveState();
                    } else if (built is not null) {
                        built = null;
                        again = true;
                    }
                }
            }
        }
        if (built is not null) AnnouncePublishedRules();
        if (again) RebuildRules();
    }

    /// The content rule lists `texts` and Ohm's baseline convert to, kept
    /// under `key`.
    private ContentRuleListSet Converted(string key, List<(string Name, string Text)> texts) {
        var resolved = new List<string> { BaselineRules };
        string? own = null;
        foreach (var (name, text) in texts) {
            resolved.Add(text);
            if (name == CustomFiltersName) own = text;
        }
        // The lists' hiding goes through the cosmetic bridge on every
        // engine: the generic rules as elements appear, and the sites' own
        // from its first answer. In the lists, a site's hiding rule matches
        // every address and is weighed on every load the page makes. The
        // person's own hiding, which Hide Elements writes, stays here: few
        // rules, which WebKit applies before a page first renders and in a
        // sheet the page can neither reach nor outrank.
        // Own filters that only block hide nothing, and are not converted twice.
        List<byte[]> hiding = [];
        if (own is not null && ContainsCosmeticRule(own)) {
            hiding = ContentFilter.WithContentRules([own], (json, selected) => {
                var kept = new List<byte[]>(selected.Rules.Count);
                foreach (var range in selected.Rules) kept.Add(json[range].ToArray());
                return kept;
            }, Hides);
        }
        return ContentFilter.WithContentRules(resolved, (json, rules) => Split(key, json, rules, hiding), rule => !Hides(rule));
    }

    /// Whether the action hides elements, not merely a trigger spelling the same word.
    private static bool Hides(ReadOnlySpan<byte> rule) {
        if (rule.IndexOf("css-display-none"u8) < 0) return false;
        var reader = new Utf8JsonReader(rule);
        if (!reader.Read() || reader.TokenType != JsonTokenType.StartObject) return false;
        while (reader.Read() && reader.TokenType == JsonTokenType.PropertyName) {
            bool action = reader.ValueTextEquals("action"u8);
            reader.Read();
            if (!action) {
                reader.Skip();
                continue;
            }
            if (reader.TokenType != JsonTokenType.StartObject) return false;
            while (reader.Read() && reader.TokenType == JsonTokenType.PropertyName) {
                bool type = reader.ValueTextEquals("type"u8);
                reader.Read();
                if (type) return reader.TokenType == JsonTokenType.String && reader.ValueTextEquals("css-display-none"u8);
                reader.Skip();
            }
            return false;
        }
        return false;
    }

    /// Whether `text` holds a hiding rule, or an exception to one, by the
    /// delimiters that set them apart from the rules that block.
    private static bool ContainsCosmeticRule(string text) {
        foreach (var delimiter in CosmeticDelimiters)
            if (text.Contains(delimiter, StringComparison.Ordinal)) return true;
        return false;
    }

    /// What separates a hiding rule's sites from its selector.
    private static readonly string[] CosmeticDelimiters = ["##", "#@#", "#?#", "#$#", "#@$#", "#@?#"];

    /// The compiled lists for `rules`: as many rules as fit beside every
    /// exception, the exceptions after them in each list, since an exception
    /// reaches only the rules before it in its own list.
    private ContentRuleListSet Split(string key, ReadOnlySpan<byte> json, ContentFilter.ContentRules rules,
        List<byte[]> hiding) {
        int room = RulesPerList - rules.Exceptions.Count;
        if (room <= 0) throw new InvalidOperationException("The lists hold more exceptions than one compiled list can.");
        var identifiers = new List<string>();
        int count = rules.Rules.Count + hiding.Count;
        for (int start = 0; start < count; start += room) {
            string identifier = Identifier(key, identifiers.Count);
            string? path = folder is null ? null : RulesPath(identifier);
            if (path is not null) Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            // Stream the same bytes to disk or into the in-memory cache.
            // Buffer the small writes so compression runs on whole blocks.
            using var memory = path is null ? new MemoryStream() : null;
            int end = Math.Min(start + room, count);
            int characters = 0;
            using (Stream output = memory is not null
                ? new BufferedStream(new BrotliStream(memory, CompressionLevel.Fastest), 65536)
                : new FileStream(path + ".pending", FileMode.Create, FileAccess.Write, FileShare.None, 65536)) {
                void Write(ReadOnlySpan<byte> bytes) {
                    if (memory is not null) characters += Encoding.UTF8.GetCharCount(bytes);
                    output.Write(bytes);
                }
                Write("["u8);
                for (int index = start; index < end; index++) {
                    if (index > start) Write(","u8);
                    Write(index < rules.Rules.Count ? json[rules.Rules[index]] : hiding[index - rules.Rules.Count]);
                }
                foreach (var exception in rules.Exceptions) {
                    Write(","u8);
                    Write(json[exception]);
                }
                Write("]"u8);
            }
            if (memory is not null) {
                var source = memory.ToArray();
                lock (gate) heldSources[identifier] = (source, characters);
            } else {
                File.Move(path + ".pending", path!, overwrite: true);
            }
            identifiers.Add(identifier);
        }
        return new(identifiers);
    }

    /// The key of the rules `inputs` convert to on this platform: it changes
    /// with any list's text, with the converter and with the conditions.
    private string RulesKey(IReadOnlyList<Input> inputs) => FilterKey(RulesRevision, conditions, inputs);

    private static string Identifier(string key, int index) => $"{IdentifierPrefix}{key[..16]}.{index}";

    /// Puts the set converted for `key` in force. The caller holds the lock.
    private void Publish(string key, ContentRuleListSet set) {
        if (publishedKey is not null && publishedKey != key) previous = (publishedKey, published);
        published = set;
        publishedKey = key;
        string? buildingPrefix = buildingKey is null ? null : $"{IdentifierPrefix}{buildingKey[..16]}.";
        bool IsBuilding(string name) => buildingPrefix is not null
            && (name.StartsWith(buildingPrefix, StringComparison.Ordinal) || name == buildingKey);
        if (folder is null) {
            foreach (var stale in heldSources.Keys.Where(identifier => !set.Identifiers.Contains(identifier) && !IsBuilding(identifier)).ToList())
                heldSources.Remove(stale);
            return;
        }
        // A rules file neither this set, the one before it, nor a conversion in
        // flight names is never asked for again. The one before stays, so
        // switching back, as when a list is turned off and on, restores it at once.
        try {
            foreach (var path in Directory.EnumerateFiles(Path.Combine(folder, "rules"))) {
                string name = Path.GetFileNameWithoutExtension(path);
                bool named = set.Identifiers.Contains(name) || name == key || IsBuilding(name)
                    || (previous is { } before && (before.Set.Identifiers.Contains(name) || name == before.Key));
                if (!named) File.Delete(path);
            }
        } catch (Exception error) when (error is IOException or UnauthorizedAccessException) {
            // Stale files are left for the next set to remove.
        }
    }

    /// The set an earlier conversion stored for `key`, when every list of it
    /// is still there. The caller holds the lock.
    private ContentRuleListSet? StoredRules(string key) {
        if (folder is null || !File.Exists(Path.Combine(folder, "rules", key + ".count"))) return null;
        if (!int.TryParse(File.ReadAllText(Path.Combine(folder, "rules", key + ".count")), out int count)) return null;
        var identifiers = Enumerable.Range(0, count).Select(index => Identifier(key, index)).ToList();
        return identifiers.All(identifier => File.Exists(RulesPath(identifier))) ? new(identifiers) : null;
    }

    /// The set an earlier launch converted last, whatever lists it was for,
    /// when every list of it is still there.
    private ContentRuleListSet? LastStoredRules() {
        if (folder is null) return null;
        try {
            return new DirectoryInfo(Path.Combine(folder, "rules")).EnumerateFiles("*.count")
                .OrderByDescending(file => file.LastWriteTimeUtc)
                .Select(file => StoredRules(Path.GetFileNameWithoutExtension(file.Name)))
                .FirstOrDefault(stored => stored is { Identifiers.Count: > 0 });
        } catch (Exception error) when (error is IOException or UnauthorizedAccessException) {
            return null;
        }
    }

    private string RulesPath(string identifier) => Path.Combine(folder!, "rules", identifier + ".json");

    #endregion
}
