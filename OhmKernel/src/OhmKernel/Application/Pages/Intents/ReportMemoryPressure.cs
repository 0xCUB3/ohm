using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// The system asks for memory back at `Level`. The core unloads pages nobody
/// sees, heavier engines first and oldest hidden page first within each,
/// up to the platform's limit. A page a window shows, one running media (playing,
/// capturing, or holding a Picture in Picture window, even paused), one
/// whose tab keeps its page loaded or an agent uses, and a Quick Window's or
/// Peek's page all stay.
public sealed record ReportMemoryPressure(MemoryPressureLevel Level) : PageIntent {
    #region Actions - Pages

    /// Unloads the pages memory pressure may take back: off screen, live on
    /// an engine that can bring them back, showing a document, owned by a tab
    /// that does not keep its page loaded and no agent uses, and running no
    /// media. A page that
    /// has shown no document yet stays: nothing of it could come back, and a
    /// popup waiting for its first document would lose the page that opened
    /// it. Each page unloaded closes keeping its state, which its tab keeps.
    internal override void Apply(Pages pages, PageTurn turn) {
        pages.Stamp(pages.Clock.Now, turn.Issue);
        var candidates = pages.ReleasableCandidates(underPressure: true);
        foreach (var page in candidates.Take(pages.Device.Platform.ReleaseLimit(Level, candidates.Length)))
            pages.Unload(page, turn);
    }

    #endregion

    #region Actions - Routing

    /// Unloads the pages in a turn, then gives back what the filters keep,
    /// outside the core's lock.
    internal override IReadOnlyList<Change> Route(OhmApp app) {
        var changes = base.Route(app);
        app.Filters.RelieveMemoryPressure(Level);
        return changes;
    }

    #endregion
}
