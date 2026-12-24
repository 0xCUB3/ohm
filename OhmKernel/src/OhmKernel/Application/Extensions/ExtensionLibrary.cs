using System.Collections.Immutable;

using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// The extensions of one profile, which is the one list the person has: each
/// extension once, in the order the toolbar shows them, with what the person
/// chose for it and what each engine last said of its own copy. Engines are
/// places the list runs in. An engine that was not running when the person
/// changed something is behind until it reports, and the library then says
/// what it still has to do. Immutable; the device store keeps it.
///
/// Its rules, which `OhmKernel/proofs/extensions` models:
/// - an extension leaves the list only when the person removes it, in Ohm or
///   on an engine's own page, never because an engine lost its copy;
/// - a removed extension stays removed whatever an engine that has not heard
///   of it yet reports;
/// - a report that repeats what the engine last said changes nothing, so an
///   answer to an older request never undoes a newer choice.
internal sealed class ExtensionLibrary {
    #region Static Variables

    /// A profile no engine has reported yet.
    public static readonly ExtensionLibrary Unmet = new([], []);

    #endregion

    #region Variables

    /// The extensions in toolbar order, with those the person removed that an
    /// engine still has to remove.
    public ImmutableList<LibraryExtension> Extensions { get; }

    /// The engines that have ever said what they keep for the profile, so
    /// what each brought from before the library is taken in once.
    public ImmutableHashSet<EngineKind> Met { get; }

    /// Whether any engine has, so the list is worth showing.
    public bool IsKnown => !Met.IsEmpty;

    #endregion

    #region Constructors

    public ExtensionLibrary(ImmutableList<LibraryExtension> extensions, ImmutableHashSet<EngineKind> met) {
        Extensions = extensions;
        Met = met;
    }

    #endregion

    #region Actions - Reading

    /// The extension `extensionId` the person has, or null.
    public InstalledExtension? Extension(string extensionId) =>
        Extensions.Find(kept => !kept.IsRemoved && kept.Id == extensionId)?.Extension;

    /// The list as the person sees it, naming for each extension the engines
    /// of `engines` that cannot run it.
    public IReadOnlyList<InstalledExtension> Listed(IReadOnlyCollection<Engine> engines) =>
        [.. Extensions.Where(kept => !kept.IsRemoved).Select(kept => kept.Extension with {
            UnavailableEngines = [.. engines.Where(engine => !kept.RunsIn(engine)).Select(engine => engine.Kind)]
        })];

    #endregion

    #region Actions - Hearing

    /// This library once `engine` reported that it keeps `reported`. In the
    /// `isFirst` report since the engine began running the profile, a copy
    /// the list has and the engine does not is one the engine lost, which the
    /// library has it install again. In a later one, a copy that alone went
    /// missing is one the person removed on the engine's own page, which
    /// removes it everywhere; several at once are lost ones too. `lead` is
    /// the engine whose words describe an extension while it keeps it, and
    /// `asked` what the core asked of the engine and not heard back.
    public ExtensionLibrary Hearing(EngineKind engine, IReadOnlyList<InstalledExtension> reported, bool isFirst, EngineKind? lead,
        Func<string, ExtensionRequests> asked) {
        var byId = new Dictionary<string, InstalledExtension>(StringComparer.Ordinal);
        foreach (var extension in reported) byId.TryAdd(extension.Id, LibraryExtension.Canonical(extension));
        bool removedThere = !isFirst && Extensions.Count(kept => kept.IsKept(engine) && !byId.ContainsKey(kept.Id)) == 1;
        var next = ImmutableList.CreateBuilder<LibraryExtension>();
        foreach (var kept in Extensions) {
            var heard = byId.Remove(kept.Id, out var extension)
                ? kept.Hearing(engine, extension, lead, asked(kept.Id))
                : kept.Missing(engine, removedThere);
            if (heard is not null) next.Add(heard);
        }
        next.AddRange(reported.Where(extension => byId.Remove(extension.Id))
            .Select(extension => LibraryExtension.Adopting(engine, LibraryExtension.Canonical(extension))));
        return With(next.ToImmutable(), Met.Add(engine));
    }

    #endregion

    #region Actions - Changing

    /// This library with the extension `extensionId` as `change` leaves it,
    /// or without it where that leaves nothing.
    public ExtensionLibrary Changing(string extensionId, Func<LibraryExtension, LibraryExtension?> change) {
        int index = Extensions.FindIndex(kept => kept.Id == extensionId);
        if (index < 0) return this;
        return With(change(Extensions[index]) is { } changed ? Extensions.SetItem(index, changed) : Extensions.RemoveAt(index), Met);
    }

    /// This library with the package `question` describes, which the person
    /// allowed and `engine` could not run, kept for the engines that can.
    public ExtensionLibrary Keeping(ExtensionInstallQuestion question, bool withholdsSiteAccess, EngineKind engine) {
        var extension = new InstalledExtension(question.ExtensionId, question.Name, question.Version, question.Summary, Enabled: true,
            Changeable: true, question.Permissions, FromWebStore: true, OptionsUrl: null, Pinned: true,
            question.CanWithholdSiteAccess ? new(withholdsSiteAccess, []) : null, UnavailableEngines: []);
        var places = Extensions.Find(kept => kept.Id == question.ExtensionId)?.Places ?? [];
        var kept = new LibraryExtension(extension, IsRemoved: false, Package: null, places).Refusing(engine);
        int index = Extensions.FindIndex(held => held.Id == question.ExtensionId);
        return With(index < 0 ? Extensions.Add(kept) : Extensions.SetItem(index, kept), Met.Add(engine));
    }

    /// This library with the extension `extensionId` just before
    /// `beforeExtensionId`, or last when that is null or gone.
    public ExtensionLibrary Moving(string extensionId, string? beforeExtensionId) {
        if (Extensions.Find(kept => kept.Id == extensionId) is not { } moved || extensionId == beforeExtensionId) return this;
        var rest = Extensions.Remove(moved);
        int before = beforeExtensionId is null ? -1 : rest.FindIndex(kept => kept.Id == beforeExtensionId);
        return With(rest.Insert(before < 0 ? rest.Count : before, moved), Met);
    }

    /// This library, or a new one where `extensions` or `met` differ, so the
    /// store writes only what changed.
    private ExtensionLibrary With(ImmutableList<LibraryExtension> extensions, ImmutableHashSet<EngineKind> met) =>
        extensions.SequenceEqual(Extensions) && met.SetEquals(Met) ? this : new(extensions, met);

    #endregion
}
