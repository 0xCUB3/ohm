using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Text;

using OhmKernel.Application;
using OhmKernel.Contracts;

namespace OhmKernel.Native;

public static unsafe partial class Exports {
    #region Actions - Native HTTP authentication

    [UnmanagedCallersOnly(EntryPoint = "ohm_host_http_auth_begin_v1", CallConvs = [typeof(CallConvCdecl)])]
    public static int HostHttpAuthBegin(ulong handle, byte* context, nuint length, OhmBuffer* savingSpace, nint target,
        delegate* unmanaged[Cdecl]<nint, byte*, nuint, byte*, nuint, int> receive) {
        if (context == null || length is 0 or > 8192 || savingSpace == null || receive == null)
            return CoreStatus.InvalidArgument;
        *savingSpace = default;
        if (!LoginWindows.TryGetValue(handle, out var entry)) return CoreStatus.InvalidHandle;
        try {
            var reader = new WireReader(new ReadOnlySpan<byte>(context, (int)length).ToArray());
            var page = reader.ReadGuid();
            var origin = new CredentialOrigin(reader.ReadString(), reader.ReadString(), reader.ReadInt32());
            var space = new HttpAuthenticationScope((AuthenticationScheme)reader.ReadInt32(), reader.ReadString());
            bool retry = reader.ReadBool();
            reader.EnsureEnd();
            var destination = entry.Window.HttpAuthentication.Begin(new(page, origin, space), retry, (username, password) => {
                byte[] user = Encoding.UTF8.GetBytes(username);
                fixed (byte* u = user)
                fixed (byte* p = password)
                    return receive(target, u, (nuint)user.Length, p, (nuint)password.Length) == CoreStatus.Ok
                        ? LoginVaultStatus.Success : LoginVaultStatus.Cancelled;
            });
            if (destination is not null) *savingSpace = Allocate(Encoding.UTF8.GetBytes(destination));
            return CoreStatus.Ok;
        } catch (WireFormatException) {
            return CoreStatus.InvalidMessage;
        } catch {
            return CoreStatus.InternalError;
        }
    }

    [UnmanagedCallersOnly(EntryPoint = "ohm_host_http_auth_submit_v1", CallConvs = [typeof(CallConvCdecl)])]
    public static int HostHttpAuthSubmit(ulong handle, byte* page, byte* user, nuint userLength, byte* password, nuint passwordLength) {
        if (page == null || userLength > 4096 || user == null && userLength != 0
            || password == null || passwordLength is 0 or > LoginVaultCipher.MaximumPasswordBytes) return CoreStatus.InvalidArgument;
        if (!LoginWindows.TryGetValue(handle, out var entry)) return CoreStatus.InvalidHandle;
        try {
            entry.Window.HttpAuthentication.Submit(new Guid(new ReadOnlySpan<byte>(page, 16), bigEndian: true),
                Encoding.UTF8.GetString(new ReadOnlySpan<byte>(user, (int)userLength)),
                new ReadOnlySpan<byte>(password, (int)passwordLength), save: true);
            return CoreStatus.Ok;
        } catch {
            return CoreStatus.InternalError;
        }
    }

    [UnmanagedCallersOnly(EntryPoint = "ohm_host_http_auth_finish_v1", CallConvs = [typeof(CallConvCdecl)])]
    public static int HostHttpAuthFinish(ulong handle, byte* page, int succeeded) {
        if (page == null) return CoreStatus.InvalidArgument;
        if (!LoginWindows.TryGetValue(handle, out var entry)) return CoreStatus.InvalidHandle;
        try {
            entry.Window.HttpAuthentication.Finish(new Guid(new ReadOnlySpan<byte>(page, 16), bigEndian: true), succeeded != 0);
            return CoreStatus.Ok;
        } catch {
            return CoreStatus.InternalError;
        }
    }

    #endregion
}
