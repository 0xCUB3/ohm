using OhmKernel.Contracts;

namespace OhmKernel.Application;

internal sealed partial class FilterLibrary {
    #region Variables

    private bool nativeDownloads;

    #endregion

    #region Actions - Native downloads

    /// The desktop host claims the download lane before the interface starts.
    public void EnableNativeDownloads(bool protectsScriptlets) {
        lock (gate) {
            nativeDownloads = true;
            this.protectsScriptlets = protectsScriptlets;
        }
    }

    public IReadOnlyList<FilterDownload> DueNative() => Due(native: true);

    #endregion
}
