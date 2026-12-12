using System.Globalization;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

using OhmKernel.Application;
using OhmKernel.Contracts;

namespace OhmKernel.Native;

#region Types

internal sealed record HostedLoginRevision(Guid Id, Guid Owner, string Revision) {
    #region Actions - Reading

    internal LoginVaultRevision ToRevision() => new(Id, Owner, long.Parse(Revision, NumberStyles.None, CultureInfo.InvariantCulture));

    #endregion
}

internal sealed record HostedLoginSelection(Guid Space, HostedLoginRevision[] Records, Guid Destination);

internal unsafe delegate int HostedLoginRecordSink(byte* site, nuint siteLength, byte* user, nuint userLength,
    byte* secret, nuint secretLength, byte* notes, nuint notesLength, byte* sites, nuint sitesLength, int supportsCodes);

#endregion

public static unsafe partial class Exports {
    #region Static Variables

    private const int MaximumLoginSelectionBytes = 512 * 1024;
    private static readonly Encoding StrictLoginText = new UTF8Encoding(false, true);

    #endregion

    #region Actions - Native login management

    [UnmanagedCallersOnly(EntryPoint = "ohm_host_login_list_v1", CallConvs = [typeof(CallConvCdecl)])]
    public static int HostLoginList(ulong handle, byte* space, byte* filter, nuint length, OhmBuffer* result) {
        if (result == null) return CoreStatus.InvalidArgument;
        *result = default;
        if (space == null || filter == null || length is 0 or > 4096) return CoreStatus.InvalidArgument;
        if (!LoginWindows.TryGetValue(handle, out var entry)) return CoreStatus.InvalidHandle;
        try {
            if (!entry.Window.Management.ShowsSettings()) return CoreStatus.InvalidState;
            var criteria = JsonSerializer.Deserialize(new ReadOnlySpan<byte>(filter, (int)length), LoginManagementJson.Default.LoginManagementFilter);
            if (criteria?.Search is null || criteria.Sort is null || criteria.Concern is null) return CoreStatus.InvalidArgument;
            var list = entry.Window.Management.List(LoginGuid(space), criteria);
            *result = Allocate(JsonSerializer.SerializeToUtf8Bytes(list, LoginManagementJson.Default.LoginManagementList));
            return CoreStatus.Ok;
        } catch (JsonException) {
            return CoreStatus.InvalidMessage;
        } catch {
            return CoreStatus.InternalError;
        }
    }

    /// Supplies one password directly to an authorized, synchronous native recipient.
    [UnmanagedCallersOnly(EntryPoint = "ohm_host_login_read_v2", CallConvs = [typeof(CallConvCdecl)])]
    public static int HostLoginRead(ulong handle, byte* selection, nuint length, nint target,
        delegate* unmanaged[Cdecl]<nint, byte*, nuint, byte*, nuint, byte*, nuint, byte*, nuint, byte*, nuint, int> sink) {
        if (sink == null) return CoreStatus.InvalidArgument;
        return ReadHostedLogin(handle, selection, length, (site, siteLength, user, userLength, secret, secretLength,
            notes, notesLength, sites, sitesLength, _) => sink(target, site, siteLength, user, userLength,
                secret, secretLength, notes, notesLength, sites, sitesLength));
    }

    /// Adds a record-level code capability to the native-only inventory read.
    [UnmanagedCallersOnly(EntryPoint = "ohm_host_login_read_v3", CallConvs = [typeof(CallConvCdecl)])]
    public static int HostLoginReadWithCapabilities(ulong handle, byte* selection, nuint length, nint target,
        delegate* unmanaged[Cdecl]<nint, byte*, nuint, byte*, nuint, byte*, nuint, byte*, nuint, byte*, nuint, int, int> sink) {
        if (sink == null) return CoreStatus.InvalidArgument;
        return ReadHostedLogin(handle, selection, length, (site, siteLength, user, userLength, secret, secretLength,
            notes, notesLength, sites, sitesLength, supportsCodes) => sink(target, site, siteLength, user, userLength,
                secret, secretLength, notes, notesLength, sites, sitesLength, supportsCodes));
    }

    private static int ReadHostedLogin(ulong handle, byte* selection, nuint length, HostedLoginRecordSink sink) {
        if (!LoginWindows.TryGetValue(handle, out var entry)) return CoreStatus.InvalidArgument;
        try {
            if (!entry.Window.Management.ShowsSettings()) return CoreStatus.InvalidState;
            if (ReadLoginSelection(selection, length) is not { Records: [var record] } request) return CoreStatus.InvalidMessage;
            return ManagementReply(entry.Window.Management.Read(request.Space, record.ToRevision(), (descriptor, password) => {
                var site = StrictLoginText.GetBytes(descriptor.Origin.Spelling);
                var user = StrictLoginText.GetBytes(descriptor.Username);
                var notes = StrictLoginText.GetBytes(descriptor.Notes ?? "");
                var sites = StrictLoginText.GetBytes(string.Join('\n', descriptor.Sites.Select(origin => origin.Spelling)));
                try {
                    fixed (byte* website = site, username = user, secret = password, annotations = notes, additional = sites) {
                        return sink(website, (nuint)site.Length, username, (nuint)user.Length, secret, (nuint)password.Length,
                            annotations, (nuint)notes.Length, additional, (nuint)sites.Length,
                            descriptor.SupportsOneTimeCodes ? 1 : 0) == CoreStatus.Ok
                            ? LoginVaultStatus.Success : LoginVaultStatus.Cancelled;
                    }
                } finally {
                    CryptographicOperations.ZeroMemory(notes);
                }
            }));
        } catch (Exception error) when (error is FormatException or OverflowException or JsonException) {
            return CoreStatus.InvalidMessage;
        } catch {
            return CoreStatus.InternalError;
        }
    }

    /// Generates a password directly into a native editor.
    [UnmanagedCallersOnly(EntryPoint = "ohm_host_login_generate_v1", CallConvs = [typeof(CallConvCdecl)])]
    public static int HostLoginGenerate(ulong handle, nint target, delegate* unmanaged[Cdecl]<nint, byte*, nuint, int> sink) {
        if (sink == null || !LoginWindows.TryGetValue(handle, out var entry)) return CoreStatus.InvalidArgument;
        try {
            if (!entry.Window.Management.ShowsSettings()) return CoreStatus.InvalidState;
            var recipe = PasswordRequirements.None.Recipe(PasswordStyle.Grouped);
            Span<byte> password = stackalloc byte[recipe.Length];
            try {
                if (!StrongPasswordGenerator.Draw(recipe, password)) return CoreStatus.Empty;
                fixed (byte* secret = password) return sink(target, secret, (nuint)password.Length);
            } finally {
                CryptographicOperations.ZeroMemory(password);
            }
        } catch {
            return CoreStatus.InternalError;
        }
    }

    /// Receives a password from a native editor while its buffers are live.
    [UnmanagedCallersOnly(EntryPoint = "ohm_host_login_save_v2", CallConvs = [typeof(CallConvCdecl)])]
    public static int HostLoginSave(ulong handle, byte* selection, nuint length, byte* site, nuint siteLength, byte* user,
        nuint userLength, byte* secret, nuint secretLength, byte* notes, nuint notesLength, byte* sites, nuint sitesLength) {
        return SaveHostedLogin(handle, selection, length, site, siteLength, user, userLength, secret, secretLength,
            notes, notesLength, sites, sitesLength, null, 0);
    }

    /// Applies the optional code edit atomically with the other login fields.
    [UnmanagedCallersOnly(EntryPoint = "ohm_host_login_save_v3", CallConvs = [typeof(CallConvCdecl)])]
    public static int HostLoginSaveWithCode(ulong handle, byte* selection, nuint length, byte* site, nuint siteLength, byte* user,
        nuint userLength, byte* secret, nuint secretLength, byte* notes, nuint notesLength, byte* sites, nuint sitesLength,
        byte* code, nuint codeLength) =>
        SaveHostedLogin(handle, selection, length, site, siteLength, user, userLength, secret, secretLength,
            notes, notesLength, sites, sitesLength, code, codeLength);

    private static int SaveHostedLogin(ulong handle, byte* selection, nuint length, byte* site, nuint siteLength, byte* user,
        nuint userLength, byte* secret, nuint secretLength, byte* notes, nuint notesLength, byte* sites, nuint sitesLength,
        byte* code, nuint codeLength) {
        if (site == null || siteLength is 0 or > 4096 || user == null && userLength != 0 || userLength > 4096
            || secret == null || secretLength is 0 or > LoginVaultCipher.MaximumPasswordBytes
            || notes == null && notesLength != 0 || notesLength > LoginVaultDescriptor.MaximumNotesLength * 3
            || sites == null && sitesLength != 0 || sitesLength > LoginVaultDescriptor.MaximumSites * 1024
            || code == null && codeLength != 0 || codeLength > OneTimeCodeSetup.MaximumTextLength * 3
            || !LoginWindows.TryGetValue(handle, out var entry)) return CoreStatus.InvalidArgument;
        try {
            if (!entry.Window.Management.ShowsSettings()) return CoreStatus.InvalidState;
            if (ReadLoginSelection(selection, length) is not { Records.Length: <= 1 } request) return CoreStatus.InvalidMessage;
            string website = StrictLoginText.GetString(new ReadOnlySpan<byte>(site, (int)siteLength));
            string username = StrictLoginText.GetString(new ReadOnlySpan<byte>(user, (int)userLength));
            byte[] password = new ReadOnlySpan<byte>(secret, (int)secretLength).ToArray();
            try {
                return ManagementReply(entry.Window.Management.Save(request.Space, request.Records.SingleOrDefault()?.ToRevision(),
                    website, username, password, new(StrictLoginText.GetString(new ReadOnlySpan<byte>(notes, (int)notesLength)),
                        StrictLoginText.GetString(new ReadOnlySpan<byte>(sites, (int)sitesLength)),
                        code == null ? null : StrictLoginText.GetString(new ReadOnlySpan<byte>(code, (int)codeLength)))));
            } finally {
                CryptographicOperations.ZeroMemory(password);
            }
        } catch (Exception error) when (error is FormatException or OverflowException or JsonException or DecoderFallbackException) {
            return CoreStatus.InvalidMessage;
        } catch {
            return CoreStatus.InternalError;
        }
    }

    /// Streams the code and countdown to the protected native panel.
    [UnmanagedCallersOnly(EntryPoint = "ohm_host_login_code_v1", CallConvs = [typeof(CallConvCdecl)])]
    public static int HostLoginReadCode(ulong handle, byte* selection, nuint length, byte* preview, nuint previewLength,
        nint target, delegate* unmanaged[Cdecl]<nint, byte*, nuint, byte*, nuint, int, int> sink) {
        if (sink == null || preview == null && previewLength != 0 || previewLength > OneTimeCodeSetup.MaximumTextLength * 3
            || !LoginWindows.TryGetValue(handle, out var entry)) return CoreStatus.InvalidArgument;
        try {
            var management = entry.Window.Management;
            if (!management.ShowsSettings()) return CoreStatus.InvalidState;
            if (ReadLoginSelection(selection, length) is not { Records: [var record] } request) return CoreStatus.InvalidMessage;
            string? text = preview == null ? null : StrictLoginText.GetString(new ReadOnlySpan<byte>(preview, (int)previewLength));
            return ManagementReply(management.ReadCode(request.Space, record.ToRevision(), text, (reading, label, seconds) => {
                var title = StrictLoginText.GetBytes(label);
                Span<byte> code = stackalloc byte[8];
                try {
                    int count = reading is null ? 0 : Encoding.ASCII.GetBytes(reading.Code, code);
                    fixed (byte* name = title, value = code)
                        return sink(target, name, (nuint)title.Length, value, (nuint)count, seconds) == CoreStatus.Ok
                            ? LoginVaultStatus.Success : LoginVaultStatus.Cancelled;
                } finally {
                    CryptographicOperations.ZeroMemory(code);
                }
            }));
        } catch (Exception error) when (error is FormatException or OverflowException or JsonException or DecoderFallbackException) {
            return CoreStatus.InvalidMessage;
        } catch {
            return CoreStatus.InternalError;
        }
    }

    [UnmanagedCallersOnly(EntryPoint = "ohm_host_login_remove_v1", CallConvs = [typeof(CallConvCdecl)])]
    public static int HostLoginRemove(ulong handle, byte* selection, nuint length) =>
        ChangeManagedLogins(handle, selection, length, (management, request) =>
            request.Records.Length == 0 ? management.RemoveUnreadable(request.Space)
                : management.Remove(request.Space, [.. request.Records.Select(record => record.ToRevision())]));

    [UnmanagedCallersOnly(EntryPoint = "ohm_host_login_move_v1", CallConvs = [typeof(CallConvCdecl)])]
    public static int HostLoginMove(ulong handle, byte* selection, nuint length) =>
        ChangeManagedLogins(handle, selection, length, (management, request) =>
            management.Move(request.Space, [.. request.Records.Select(record => record.ToRevision())], request.Destination));

    private static int ChangeManagedLogins(ulong handle, byte* selection, nuint length,
        Func<LoginManagement, HostedLoginSelection, LoginVaultStatus> change) {
        if (!LoginWindows.TryGetValue(handle, out var entry)) return CoreStatus.InvalidHandle;
        try {
            if (!entry.Window.Management.ShowsSettings()) return CoreStatus.InvalidState;
            return ReadLoginSelection(selection, length) is { } request
                ? ManagementReply(change(entry.Window.Management, request)) : CoreStatus.InvalidMessage;
        } catch (Exception error) when (error is FormatException or OverflowException or JsonException) {
            return CoreStatus.InvalidMessage;
        } catch {
            return CoreStatus.InternalError;
        }
    }

    private static HostedLoginSelection? ReadLoginSelection(byte* selection, nuint length) =>
        selection != null && length is > 0 and <= MaximumLoginSelectionBytes
        && JsonSerializer.Deserialize(new ReadOnlySpan<byte>(selection, (int)length), LoginManagementJson.Default.HostedLoginSelection)
            is { Space: var id, Records: not null } request && id != Guid.Empty && request.Records.All(record => record is not null)
            ? request : null;

    private static Guid LoginGuid(byte* value) => new(new ReadOnlySpan<byte>(value, 16), bigEndian: true);

    private static int ManagementReply(LoginVaultStatus status) => status == LoginVaultStatus.Success ? CoreStatus.Ok : CoreStatus.Empty;

    #endregion
}

[JsonSourceGenerationOptions(PropertyNamingPolicy = JsonKnownNamingPolicy.CamelCase)]
[JsonSerializable(typeof(LoginManagementFilter))]
[JsonSerializable(typeof(LoginManagementList))]
[JsonSerializable(typeof(HostedLoginSelection))]
internal sealed partial class LoginManagementJson : JsonSerializerContext;
