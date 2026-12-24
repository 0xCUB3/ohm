namespace OhmKernel.Application;

/// Hands the managed heap's garbage back to the system. The core lives in an
/// app that is mostly idle, and the collector keeps what it once used until
/// its next collection, which an idle app may never run.
internal static class ManagedHeap {
    /// Whether a collection is already on its way.
    private static int pending;

    private static readonly TimeSpan Delay = TimeSpan.FromSeconds(2);

    /// Collects, compacts and returns the heap in a moment, once the work
    /// around the call is done too: opening the core, or converting, compiling
    /// or reading back filter lists, which leaves megabytes of text, little of
    /// it live.
    public static void CollectSoon() {
        if (Interlocked.Exchange(ref pending, 1) == 1) return;
        _ = Task.Delay(Delay).ContinueWith(_ => {
            Volatile.Write(ref pending, 0);
            GC.Collect(2, GCCollectionMode.Aggressive, blocking: true, compacting: true);
        }, TaskScheduler.Default);
    }
}
