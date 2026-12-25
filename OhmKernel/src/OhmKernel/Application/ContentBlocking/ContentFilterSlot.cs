using static OhmKernel.Application.ContentFilterLibrary;

namespace OhmKernel.Application;

/// Where the core puts the filter in force, for an engine that checks each
/// request itself to check against from any thread, without the core's locks
/// and without managed code. Installing a filter swaps it in; checks already
/// under way finish with the filter they began with. An empty slot allows
/// every request.
internal sealed class ContentFilterSlot : IDisposable {
    #region Variables

    private readonly SlotHandle handle;

    /// The slot's address, for an engine that checks each request through
    /// `ohm_content_filter_slot_check`. It stays valid while the slot lives.
    internal nint Address => handle.DangerousGetHandle();

    #endregion

    #region Constructors

    public ContentFilterSlot() {
        RequireCompatibleLibrary();
        handle = ohm_content_filter_slot_create();
        if (handle.IsInvalid) throw new InvalidOperationException("The content filter could not make a slot.");
    }

    #endregion

    #region Actions - Matching

    /// Whether the filter in force blocks `request`.
    public unsafe bool Blocks(ContentFilter.Request request) =>
        CheckRequest(request, (lent, decision) => ohm_content_filter_slot_check(handle, lent, decision));

    #endregion

    #region Mutators

    /// Puts `filter` in force, or empties the slot for null. The slot keeps its
    /// own retention, so the caller may dispose `filter` afterwards.
    public void Install(ContentFilter? filter) {
        int status = filter is null
            ? ohm_content_filter_slot_empty(handle)
            : ohm_content_filter_slot_install(handle, filter.Handle);
        Require(status, "install a filter");
    }

    public void Dispose() => handle.Dispose();

    #endregion
}
