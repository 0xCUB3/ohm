using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Text;

using OhmKernel.Application;

namespace OhmKernel.Native;

public static unsafe partial class Exports {
    #region Actions - Password vault Space access

    /// Resolves the name of the exact pending Space request for the native verification prompt.
    [UnmanagedCallersOnly(EntryPoint = "ohm_host_login_unlock_name_v1", CallConvs = [typeof(CallConvCdecl)])]
    public static int HostLoginUnlockName(ulong handle, byte* space, byte* request, OhmBuffer* result) {
        if (result == null) return CoreStatus.InvalidArgument;
        *result = default;
        if (space == null || request == null || !LoginWindows.TryGetValue(handle, out var entry)) return CoreStatus.InvalidArgument;
        try {
            if (entry.Window.Management.PendingUnlockName(LoginGuid(space), LoginGuid(request)) is not { } name) return CoreStatus.Empty;
            *result = Allocate(Encoding.UTF8.GetBytes(name));
            return CoreStatus.Ok;
        } catch {
            return CoreStatus.InternalError;
        }
    }

    /// Records native verification before allowing the renderer to complete the pending request.
    [UnmanagedCallersOnly(EntryPoint = "ohm_host_login_unlock_attest_v1", CallConvs = [typeof(CallConvCdecl)])]
    public static int HostLoginUnlockAttest(ulong handle, byte* space, byte* request) {
        if (space == null || request == null || !LoginWindows.TryGetValue(handle, out var entry)) return CoreStatus.InvalidArgument;
        try {
            return entry.Window.Management.AttestUnlock(LoginGuid(space), LoginGuid(request)) ? CoreStatus.Ok : CoreStatus.Empty;
        } catch {
            return CoreStatus.InternalError;
        }
    }

    #endregion
}
