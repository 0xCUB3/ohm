using System.Text;

namespace OhmKernel.Application;

internal sealed partial class FilterLibrary {
    #region Variables

    private ContentFilter? protectedScriptlets;
    private string? protectedScriptletKey;
    private bool protectsScriptlets;
    /// The key the catalog's copies compile to as the latest rebuild found
    /// them, the one compiling, and whether others are wanted after it.
    private string? wantedProtectedScriptletKey;
    private string? buildingProtectedScriptletKey;
    private bool protectedRebuildWanted;
    /// Held while a rebuild reads the lists and decides, so the key it records
    /// as wanted is the latest.
    private readonly Lock protectedLoadGate = new();

    /// The protected pages' filter in force, or null, for tests.
    internal ContentFilter? ProtectedScriptletFilter {
        get {
            lock (gate) return protectedScriptlets;
        }
    }

    #endregion

    #region Actions - Protected scriptlets

    private List<Input> ProtectedInputs(FilterPreferences chosen) {
        var inputs = new List<Input>();
        if (copies.GetValueOrDefault(ResourcesName)?.Digest != resourcesDigest) return inputs;
        foreach (var source in Lists(chosen).Where(IsCatalog)) {
            if (copies.GetValueOrDefault(source.Name) is { Native: true, Digest: { } digest })
                inputs.Add(new(source.Name, digest, ScopeOf(source.Id, chosen)));
        }
        if (inputs.Count > 0) inputs.Add(new(ResourcesName, resourcesDigest));
        return inputs;
    }

    /// Compiles the protected pages' filter again unless the one in force
    /// matches the catalog copies the native host fetched. The one in force
    /// for other copies goes at once.
    private void RebuildProtectedScriptlets() {
        lock (protectedLoadGate) {
            var chosen = preferences();
            lock (gate) {
                if (stopped || !protectsScriptlets) return;
                var inputs = ProtectedInputs(chosen);
                string key = EngineKey(inputs);
                wantedProtectedScriptletKey = key;
                protectedRebuildWanted = key != protectedScriptletKey && key != buildingProtectedScriptletKey;
                if (protectedScriptletKey == key) return;
                Retire(protectedScriptlets);
                protectedScriptlets = null;
                protectedScriptletKey = null;
                // Without inputs there is nothing to build, which holds until they change.
                if (inputs.Count == 0) protectedScriptletKey = key;
                if (buildingProtectedScriptletKey is not null || inputs.Count == 0) return;
                protectedRebuildWanted = false;
                buildingProtectedScriptletKey = key;
                long writes = copyWrites;
                StartWorker(() => BuildProtectedScriptlets(key, inputs, writes));
            }
        }
    }

    private void BuildProtectedScriptlets(string key, IReadOnlyList<Input> inputs, long writes) {
        ContentFilter? built = null;
        bool stale = false, again;
        try {
            if (VerifiedText(ResourcesName, resourcesDigest, writes) is { } resources && InputTexts(inputs, "", writes) is { } texts) {
                // An editable rule or a custom URL can be set by the
                // interface. Neither may contribute code in a protected page.
                var catalog = texts.Select(input => input.Text.Resolved(engineConditions)).ToList();
                if (catalog.Count > 0) built = ContentFilter.Compile(catalog, [], resources);
            } else {
                stale = true;
            }
        } catch (Exception error) when (IsBuildFailure(error)) {
        } finally {
            lock (protectedLoadGate) {
                var chosen = preferences();
                lock (gate) {
                    buildingProtectedScriptletKey = null;
                    wantedProtectedScriptletKey = EngineKey(ProtectedInputs(chosen));
                    bool superseded = key != wantedProtectedScriptletKey && wantedProtectedScriptletKey != protectedScriptletKey;
                    again = ((protectedRebuildWanted || superseded) && !stopped) || RereadsStale(stale, writes);
                    protectedRebuildWanted = false;
                    if (!stale && !stopped && key == wantedProtectedScriptletKey) {
                        Retire(protectedScriptlets);
                        protectedScriptletKey = key;
                        protectedScriptlets = built;
                    } else {
                        built?.Dispose();
                    }
                }
            }
        }
        if (again) RebuildProtectedScriptlets();
    }

    /// The text of the copy of `name` that `digest` names, or null when the
    /// device no longer holds that copy, which is then discarded unless a
    /// copy was written since `writes`.
    private string? VerifiedText(string name, string digest, long writes) {
        if (folder is null) {
            string? text;
            lock (gate) text = heldTexts.GetValueOrDefault(name);
            if (text is not null && Digest(text) == digest) return text.TrimStart('\uFEFF');
        } else {
            // Keep a UTF-8 BOM, if present, for the digest; the normal file
            // reader removes it. This also rejects a file left ahead of its
            // saved state.
            try {
                var bytes = File.ReadAllBytes(Path.Combine(folder, "lists", name + ".txt"));
                if (Digest(bytes) == digest) return Encoding.UTF8.GetString(bytes).TrimStart('\uFEFF');
            } catch (Exception error) when (error is IOException or UnauthorizedAccessException) {
                // An unreadable copy is due again.
            }
        }
        DiscardMismatchedCopy(name, digest, writes);
        return null;
    }

    /// Forgets the copy of `name` that `digest` names once the device is found
    /// not to hold it, as an update interrupted between writing the list and
    /// its state leaves: unless `name` itself was written since `writes`, the
    /// list is due at once without validators, so no `304` keeps a copy the
    /// device lacks, and the lists compile again without it.
    private void DiscardMismatchedCopy(string name, string digest, long writes) {
        lock (gate) {
            if (copyWriteAt.GetValueOrDefault(name) > writes || !copies.TryGetValue(name, out var copy) || copy.Digest != digest)
                return;
            copies[name] = copy with { Digest = null, EntityTag = null, LastModified = null, DueAt = clock.Now };
            leases.Remove(name);
            RecordCopyWrite(name);
            SaveState();
        }
    }

    private void Retire(ContentFilter? filter) {
        if (filter is null) return;
        if (engineReaders == 0) filter.Dispose();
        else retiredEngines.Add(filter);
    }

    #endregion
}
