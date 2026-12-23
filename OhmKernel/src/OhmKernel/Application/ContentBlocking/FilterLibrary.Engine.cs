using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Nodes;

using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Application;

/// Native engine content filter compilation, cosmetic queries, and scriptlets
/// for `FilterLibrary`.
internal sealed partial class FilterLibrary {
    #region Static Variables

    /// The worlds a scriptlet runs in, as `generate.mjs` names them.
    private const string PageWorld = "page";
    private const string IsolatedWorld = "isolated";

    #endregion

    #region Variables

    /// The compiled filter in force, or null, for tests.
    internal ContentFilter? EngineFilter {
        get {
            lock (gate) return engine;
        }
    }

    #endregion

    #region Actions - Engine filter

    /// The address of the slot an engine that checks each request itself
    /// checks against with `ohm_content_filter_slot_check`. The first ask
    /// makes it, with the compiled filter in it; the slot lives as long as the
    /// core.
    public nint SlotAddress() {
        lock (gate) {
            engineLoading |= !engineWanted;
            engineWanted = true;
            if (slot is null) {
                slot = new ContentFilterSlot();
                // The filter compiled before an engine asked goes in at once.
                slot.Install(engine);
            }
        }
        RebuildEngine();
        lock (gate) return slot.Address;
    }

    /// What a document at `url` hides beyond what its engine blocks: on the
    /// `first` ask, the site's hiding rules and procedural filters; on every
    /// ask, the generic rules for the `classes` and `ids` it shows, one rule
    /// per selector so a selector the engine cannot read costs only itself, and
    /// the `resources` the filter blocks, whose elements collapse. Before the
    /// filter is compiled, nothing, marked `Pending` so the document asks
    /// again rather than keeping an empty first answer; so too while a device
    /// that subscribes to lists has a filter without any, as from its first
    /// launch until they arrive. The ask never waits.
    public CosmeticFilters Cosmetics(string url, bool first, IReadOnlyList<string> classes, IReadOnlyList<string> ids,
        IReadOnlyList<PageResource> resources) {
        ArgumentNullException.ThrowIfNull(url);
        return Reading((current, compiling) => current is { HoldsLists: false } && Lists(preferences()).Any()
            ? new(true, "", [], [], Pending: true)
            : CosmeticsWith(current, compiling, url, first, classes, ids, resources));
    }

    private static CosmeticFilters CosmeticsWith(ContentFilter? current, bool compiling, string url, bool first,
        IReadOnlyList<string> classes, IReadOnlyList<string> ids, IReadOnlyList<PageResource> resources) {
        if (current is null) return new(true, "", [], [], Pending: compiling);
        // A later ask about nothing new hides nothing new.
        if (!first && classes.Count == 0 && ids.Count == 0 && resources.Count == 0) return new(true, "", [], []);
        var page = current.ResourcesFor(url);
        IReadOnlyList<string> site = first ? page.HideSelectors : [];
        IReadOnlyList<string> generic = page.GenericHide || classes.Count + ids.Count == 0 ? []
            : current.HiddenSelectors(classes, ids, page.Exceptions);
        return new(true, Style(site, generic), first ? page.ProceduralActions : [], Collapsed(current, url, resources));
    }

    /// One rule per selector of `site` and `generic`, each once.
    private static string Style(IReadOnlyList<string> site, IReadOnlyList<string> generic) {
        if (site.Count + generic.Count == 0) return "";
        var style = new StringBuilder();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (var selectors in (ReadOnlySpan<IReadOnlyList<string>>)[site, generic])
            foreach (var selector in selectors)
                if (seen.Add(selector)) style.Append(selector).Append("{display:none!important}\n");
        return style.ToString();
    }

    /// The addresses of `resources` the filter blocks for a document at `url`,
    /// each once, whose elements collapse.
    private static IReadOnlyList<string> Collapsed(ContentFilter current, string url, IReadOnlyList<PageResource> resources) {
        if (resources.Count == 0) return [];
        var collapse = new List<string>();
        HashSet<string>? seen = null;
        foreach (var resource in resources)
            if (current.Blocks(new ContentFilter.Request(resource.Url, url, resource.Kind.RequestKind))
                && (seen ??= new(StringComparer.Ordinal)).Add(resource.Url))
                collapse.Add(resource.Url);
        return collapse;
    }

    /// The scriptlets the filter runs in a document at `url`, before the
    /// page's scripts, as one script for each world they run in; empty for
    /// none, or before the filter is compiled. uBlock's scriptlets share state
    /// through a `scriptletGlobals` object their runner declares, so the script
    /// declares it too, in a function of its own that keeps their names off the
    /// page, beside the `scriptletWorld` each scriptlet checks: the engine
    /// answers every world's scriptlets together. The isolated script also
    /// hides what the lists hide on the site, so the document never paints it
    /// before the cosmetic bridge's first answer.
    public DocumentScriptlets Scriptlets(string url, bool protectedPage = false) {
        ArgumentNullException.ThrowIfNull(url);
        var (script, hidden) = Reading((current, _) => current is null ? ("", [])
            : (current.ResourcesFor(url).InjectedScript, current.SiteSelectors(url)), protectedPage);
        return new(InWorld(PageWorld, script), HidingFromTheStart(hidden) + InWorld(IsolatedWorld, script));
    }

    /// A script that hides `selectors` until the bridge, whose own sheet holds
    /// them too, has had time to answer; empty for none.
    private static string HidingFromTheStart(IReadOnlyList<string> selectors) => selectors.Count == 0 ? "" : $$"""
        (() => { try {
        const sheet = new CSSStyleSheet();
        for (const selector of {{new JsonArray([.. selectors.Select(selector => JsonValue.Create(selector))]).ToJsonString()}}) {
          try { sheet.insertRule(selector + "{display:none!important}"); } catch {}
        }
        document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet];
        addEventListener("load", () => setTimeout(() => {
          document.adoptedStyleSheets = document.adoptedStyleSheets.filter((other) => other !== sheet);
        }, 1000), { once: true });
        } catch {} })();

        """;

    /// `script` as `world` runs it, or empty when no scriptlet in it runs there.
    private static string InWorld(string world, string script) =>
        script.Contains($"scriptletWorld !== '{world}'", StringComparison.Ordinal)
            ? $"(function () {{\nconst scriptletGlobals = {{}};\nconst scriptletWorld = '{world}';\n{script}\n}})();\n" : "";

    /// What `use` answers from the engine in force, which a rebuild that
    /// replaces it meanwhile frees only after `use` is done, and whether a
    /// compile or load is still under way when none is in force. A protected
    /// page reads only its own filter, which memory pressure never lets go of.
    /// The first ask starts compiling the filter, which no list change does
    /// before one, or loads back at once what an earlier compile saved; an
    /// ask meanwhile waits for that load. No ask waits for a compile.
    private T Reading<T>(Func<ContentFilter?, bool, T> use, bool protectedPage = false) {
        ContentFilter? current;
        bool compiling;
        while (true) {
            bool rebuild = false;
            lock (gate) {
                if (!stopped && (!engineWanted || (engine is null && engineLoading))) {
                    engineLoading |= !engineWanted;
                    engineWanted = true;
                    rebuild = true;
                } else {
                    current = protectedPage ? protectedScriptlets : engine;
                    compiling = current is null && !stopped && (engineLoading || buildingEngineKey is not null);
                    engineReaders++;
                    break;
                }
            }
            if (rebuild) RebuildEngine();
        }
        try {
            return use(current, compiling);
        } finally {
            lock (gate) {
                if (--engineReaders == 0) {
                    foreach (var retired in retiredEngines) retired.Dispose();
                    retiredEngines.Clear();
                }
            }
        }
    }

    /// Compiles the engine filter again unless the one in force matches the
    /// lists: with none in force, at once from what an earlier compile saved,
    /// even while one for other lists compiles, or else on a worker. Only
    /// once an engine or a page wants the filter, and never in a stopped
    /// library. One rebuild reads the lists and decides at a time, so the
    /// lists it records as wanted are the latest, and the ones a compile
    /// under way is checked against when it ends.
    private void RebuildEngine() {
        RebuildProtectedScriptlets();
        lock (engineLoadGate) {
            var chosen = preferences();
            string key;
            List<(string Name, string Digest)> inputs;
            bool load;
            long writes;
            lock (gate) {
                engineLoading = false;
                if (stopped || !engineWanted) return;
                writes = copyWrites;
                (key, inputs) = RefreshWantedEngine(chosen);
                // A compile under way for other lists is put in force only if
                // they are wanted again; one for the lists in force never is.
                engineRebuildWanted = key != engineKey && key != buildingEngineKey;
                if (key == engineKey) return;
                // With no filter in force, what an earlier compile saved loads
                // at once, whatever compiles meanwhile. Without a saved copy to
                // check, start the worker under the same lock so no reader sees
                // a gap between `engineLoading` and `buildingEngineKey`.
                load = engine is null && folder is not null && key != buildingEngineKey;
                if (!load) {
                    if (buildingEngineKey is null) {
                        engineRebuildWanted = false;
                        buildingEngineKey = key;
                        StartWorker(() => BuildEngine(key, inputs, chosen.CustomFilters, writes));
                    }
                    return;
                }
                engineLoading = true;
            }
            ContentFilter? loaded = null;
            string loadedKey = key;
            if (load) {
                try {
                    (loadedKey, _, var resources) = WithResources(key, inputs, writes);
                    loaded = SavedEngine(loadedKey, inputs, resources);
                } catch (Exception error) when (IsBuildFailure(error)) {
                }
            }
            lock (gate) {
                engineLoading = false;
                if (stopped || !engineWanted) {
                    loaded?.Dispose();
                    return;
                }
                writes = copyWrites;
                (key, inputs) = RefreshWantedEngine(chosen);
                if (loaded is not null && IsWantedEngine(loadedKey)) {
                    slot?.Install(loaded);
                    Retire(engine);
                    engine = loaded;
                    engineKey = loadedKey;
                    bool needsResources = loadedKey != wantedEngine.Key;
                    engineRebuildWanted = needsResources && buildingEngineKey != key;
                    if (needsResources && buildingEngineKey is null) {
                        engineRebuildWanted = false;
                        buildingEngineKey = key;
                        StartWorker(() => BuildEngine(key, inputs, chosen.CustomFilters, writes));
                    }
                } else {
                    loaded?.Dispose();
                    if (key == engineKey) {
                        engineRebuildWanted = false;
                    } else if (buildingEngineKey is null) {
                        engineRebuildWanted = false;
                        buildingEngineKey = key;
                        StartWorker(() => BuildEngine(key, inputs, chosen.CustomFilters, writes));
                    } else {
                        engineRebuildWanted = key != buildingEngineKey;
                    }
                }
            }
        }
    }

    /// `key` and `inputs` with the pinned resources they name, read from the
    /// folder. When it no longer holds those bytes, the filter is kept under
    /// a key that does not name them, so it compiles again once they arrive,
    /// and the copy is discarded unless one was written since `writes`.
    private (string Key, IReadOnlyList<(string Name, string Digest)> Inputs, string? Resources) WithResources(string key,
        IReadOnlyList<(string Name, string Digest)> inputs, long writes) {
        if (!inputs.Any(input => input.Name == ResourcesName)) return (key, inputs, null);
        if (VerifiedText(ResourcesName, resourcesDigest, writes) is { } resources) return (key, inputs, resources);
        inputs = [.. inputs.Where(input => input.Name != ResourcesName)];
        return (EngineKey(inputs), inputs, null);
    }

    /// Whether `error` is how compiling or loading a filter fails, which
    /// leaves the filter in force.
    private static bool IsBuildFailure(Exception error) => error is InvalidOperationException or IOException
        or UnauthorizedAccessException or DllNotFoundException or EntryPointNotFoundException;

    /// Compiles the filter `inputs` name, or loads what an earlier compile
    /// saved for them, and puts it in force if they are still wanted. Saving
    /// it, putting it in force and pruning the other saved filters happen
    /// under `engineLoadGate`, so no rebuild changes the lists wanted
    /// meanwhile: only the wanted lists' filter is ever saved.
    private void BuildEngine(string key, IReadOnlyList<(string Name, string Digest)> inputs, string customFilters,
        long writes) {
        ContentFilter? built = null;
        byte[]? compiled = null;
        bool stale = false, again, installed = false;
        try {
            (key, inputs, var resources) = WithResources(key, inputs, writes);
            built = SavedEngine(key, inputs, resources);
            if (built is null) {
                if (InputTexts(inputs, customFilters, writes) is { } texts) {
                    // Ohm's own baseline and the catalog's lists may run the
                    // scriptlets uBlock keeps for trusted lists; the lists the
                    // person added and their own filters may not.
                    var chosen = new List<string> { BaselineRules };
                    var added = new List<string>();
                    foreach (var (name, text) in texts)
                        (FilterList.Named(name) is not null ? chosen : added).Add(new FilterListText(text).Resolved(engineConditions));
                    built = ContentFilter.Compile(chosen, added, resources);
                    built.HoldsLists = HoldsLists(inputs);
                    if (folder is not null) compiled = built.Save();
                } else {
                    stale = true;
                }
            }
        } catch (Exception error) when (IsBuildFailure(error)) {
            built?.Dispose();
            built = null;
            compiled = null;
        } finally {
            lock (engineLoadGate) {
                var chosen = preferences();
                bool save;
                lock (gate) {
                    RefreshWantedEngine(chosen);
                    save = compiled is not null && !stopped && IsWantedEngine(key);
                }
                if (save && !TrySaveEngine(key, compiled!)) {
                    built!.Dispose();
                    built = null;
                }
                lock (gate) {
                    // Refresh `wantedEngine` again under `gate` in case a
                    // download replaced a copy while the `.dat` was writing.
                    RefreshWantedEngine(chosen);
                    buildingEngineKey = null;
                    // If the build fell back without resources while pinned
                    // resources arrived again and no full filter is in force yet,
                    // compile once more with them.
                    bool needsResources = built is not null && key != wantedEngine.Key && IsWantedEngine(key);
                    bool superseded = !IsWantedEngine(key) && wantedEngine.Key != engineKey;
                    again = (engineRebuildWanted || RereadsStale(stale, writes) || needsResources || superseded)
                        && engineWanted && !stopped;
                    engineRebuildWanted = false;
                    // Keep `engineLoading` set across the handoff when another
                    // rebuild is queued so a cold cosmetic ask never sees a
                    // false non-pending gap before `RebuildEngine` starts it.
                    if (again) engineLoading = true;
                    // A filter for lists no longer wanted is not put in force, nor
                    // one memory pressure let go of while it compiled: the next
                    // ask loads it back from what this compile saved. Only once it
                    // is in force do the other saved filters go.
                    if (engineWanted && !stopped && built is not null && IsWantedEngine(key)) {
                        slot?.Install(built);
                        Retire(engine);
                        engine = built;
                        engineKey = key;
                        installed = true;
                        PruneSavedEngines();
                    } else {
                        built?.Dispose();
                    }
                }
            }
        }
        // Documents already open hide what the new filter names too.
        if (installed) announce(new CosmeticFiltersChanged());
        if (again) RebuildEngine();
    }

    /// Updates `wantedEngine` from `chosen` and answers the key and inputs it
    /// names. The caller holds `engineLoadGate` and `gate`.
    private (string Key, List<(string Name, string Digest)> Inputs) RefreshWantedEngine(FilterPreferences chosen) {
        var inputs = Inputs(chosen);
        string withoutResources = EngineKey(inputs);
        if (copies.GetValueOrDefault(ResourcesName)?.Digest is { } resources && resources == resourcesDigest)
            inputs.Add((ResourcesName, resources));
        string key = EngineKey(inputs);
        wantedEngine = (key, withoutResources);
        return (key, inputs);
    }

    /// Whether the latest rebuild wants the filter `key` names: with the
    /// pinned resources, or without them unless the full filter is already in
    /// force. The caller holds the lock.
    private bool IsWantedEngine(string key) =>
        key == wantedEngine.Key || (key == wantedEngine.WithoutResources && engineKey != wantedEngine.Key);

    /// The key of the engine filter `inputs` compile to: it changes with any
    /// list's text, with the engine and with the conditions.
    private string EngineKey(IReadOnlyList<(string Name, string Digest)> inputs) {
        var description = new StringBuilder("engine:").Append(EngineRevision).Append(':').Append(BaselineDigest).Append('\n');
        description.AppendJoin(',', engineConditions.Order(StringComparer.Ordinal)).Append('\n');
        foreach (var (name, digest) in inputs) description.Append(name).Append(':').Append(digest).Append('\n');
        return Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(description.ToString())));
    }

    /// The engine filter an earlier compile saved for `key`, with `resources`,
    /// or null. A filter this library cannot read, such as one a previous
    /// version saved, is compiled again.
    private ContentFilter? SavedEngine(string key, IReadOnlyList<(string Name, string Digest)> inputs, string? resources) {
        if (folder is null) return null;
        string path = Path.Combine(folder, "engine", key[..16] + ".dat");
        var saved = File.Exists(path) ? ContentFilter.Load(File.ReadAllBytes(path), resources) : null;
        saved?.HoldsLists = HoldsLists(inputs);
        return saved;
    }

    /// Whether `inputs` name a list the device downloaded.
    private static bool HoldsLists(IReadOnlyList<(string Name, string Digest)> inputs) =>
        inputs.Any(input => input.Name is not (ResourcesName or CustomFiltersName));

    /// Saves the engine filter `compiled` for `key`, beside those saved
    /// before; answers whether it could.
    private bool TrySaveEngine(string key, byte[] compiled) {
        try {
            WriteAtomically(Path.Combine(folder!, "engine", key[..16] + ".dat"), compiled);
            return true;
        } catch (Exception error) when (error is IOException or UnauthorizedAccessException) {
            return false;
        }
    }

    /// Deletes every saved engine filter but the one in force and the ones
    /// wanted. The caller holds the lock.
    private void PruneSavedEngines() {
        if (folder is null) return;
        string?[] kept = [engineKey?[..16], wantedEngine.Key?[..16], wantedEngine.WithoutResources?[..16]];
        try {
            foreach (var saved in Directory.EnumerateFiles(Path.Combine(folder, "engine"), "*.dat"))
                if (!kept.Contains(Path.GetFileNameWithoutExtension(saved))) File.Delete(saved);
        } catch (Exception error) when (error is IOException or UnauthorizedAccessException) {
            // The next filter put in force deletes them.
        }
    }

    #endregion
}
