using System.Runtime;

namespace OhmKernel.Application;

/// Hands the managed heap's garbage back to the system. The core lives in an
/// app that is mostly idle, and the collector keeps what it once used until
/// its next collection, which an idle app may never run.
internal static class ManagedHeap {
    #region Static Variables

    /// Whether a collection is already on its way.
    private static int pending;

    /// Whether a compacting collection is already queued for critical pressure.
    private static int compactPending;

    private static readonly TimeSpan Delay = TimeSpan.FromSeconds(2);

    #endregion

    #region Actions - Collection

    /// Requests a non-blocking collection once the work around the call is
    /// done, without stalling active interaction with a compacting pause.
    public static void CollectSoon() {
        if (Interlocked.Exchange(ref pending, 1) == 1) return;
        _ = Task.Delay(Delay).ContinueWith(_ => {
            Volatile.Write(ref pending, 0);
            GC.Collect(2, GCCollectionMode.Optimized, blocking: false, compacting: false);
        }, TaskScheduler.Default);
    }

    /// Requests a background compacting collection under critical memory
    /// pressure so freed filter buffers return to the system without blocking
    /// the caller's thread.
    public static void CompactSoon() {
        if (Interlocked.Exchange(ref compactPending, 1) == 1) return;
        _ = Task.Run(() => {
            Volatile.Write(ref compactPending, 0);
            GCSettings.LargeObjectHeapCompactionMode = GCLargeObjectHeapCompactionMode.CompactOnce;
            GC.Collect(GC.MaxGeneration, GCCollectionMode.Aggressive, blocking: true, compacting: true);
        });
    }

    #endregion
}
