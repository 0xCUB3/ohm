using System.Collections.Concurrent;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

using OhmKernel.Application;
using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Native;

public static unsafe partial class Exports {
    #region Types

    private delegate int ReceiveHostedLogin(byte* form, nuint formLength, int reading, int userIndex, byte* user, nuint userLength,
        int passwordIndex, byte* password, nuint passwordLength, int* generated, nuint generatedCount, byte* id, byte* owner,
        long revision, int fillsCode);

    #endregion

    #region Static Variables

    private static readonly ConcurrentDictionary<ulong, (ulong App, HostedLoginWindow Window)> LoginWindows = new();
    private static readonly IReadOnlySet<SpaceAccessAssignment> NoProtectedSpaceGrants = new HashSet<SpaceAccessAssignment>();

    #endregion

    #region Actions - Credential host exports

    /// Opens the host's per-window session. The host supplies an isolated profile root.
    [UnmanagedCallersOnly(EntryPoint = "ohm_host_login_open_v1", CallConvs = [typeof(CallConvCdecl)])]
    public static int HostLoginOpen(ulong app, byte* window, byte* root, nuint rootLength, ulong* handle) =>
        OpenHostedLogin(app, window, root, rootLength, handle, addresses: false, cards: false);

    [UnmanagedCallersOnly(EntryPoint = "ohm_host_login_open_v2", CallConvs = [typeof(CallConvCdecl)])]
    public static int HostLoginOpenWithAddresses(ulong app, byte* window, byte* root, nuint rootLength, ulong* handle) =>
        OpenHostedLogin(app, window, root, rootLength, handle, addresses: true, cards: false);

    [UnmanagedCallersOnly(EntryPoint = "ohm_host_login_open_v3", CallConvs = [typeof(CallConvCdecl)])]
    public static int HostLoginOpenWithCards(ulong app, byte* window, byte* root, nuint rootLength, ulong* handle) =>
        OpenHostedLogin(app, window, root, rootLength, handle, addresses: true, cards: true);

    [UnmanagedCallersOnly(EntryPoint = "ohm_host_login_open_v4", CallConvs = [typeof(CallConvCdecl)])]
    public static int HostLoginOpenWithHttpAuthentication(ulong app, byte* window, byte* root, nuint rootLength, ulong* handle) =>
        OpenHostedLogin(app, window, root, rootLength, handle, addresses: true, cards: true);

    private static int OpenHostedLogin(ulong app, byte* window, byte* root, nuint rootLength, ulong* handle,
        bool addresses, bool cards) {
        if (handle == null) return CoreStatus.InvalidArgument;
        *handle = 0;
        if (!OperatingSystem.IsWindows() || window == null || root == null || rootLength is 0 or > 4096)
            return CoreStatus.InvalidArgument;
        try {
            if (!Apps.TryGetValue(app, out var ohm)) return CoreStatus.InvalidHandle;
            var windowId = new Guid(new ReadOnlySpan<byte>(window, 16), bigEndian: true);
            var path = Encoding.UTF8.GetString(new ReadOnlySpan<byte>(root, (int)rootLength));
            if (windowId == Guid.Empty || !Path.IsPathFullyQualified(path)) return CoreStatus.InvalidArgument;
            var sessions = ohm.OpenHostedLogins(windowId, path);
            var windowSession = new HostedLoginWindow(windowId, sessions.Page, sessions.Management,
                addresses ? sessions.Addresses : null, cards ? sessions.Cards : null, sessions.HttpAuthentication);
            ulong key = checked((ulong)Interlocked.Increment(ref nextHandle));
            if (!LoginWindows.TryAdd(key, (app, windowSession))) {
                windowSession.Dispose();
                return CoreStatus.InternalError;
            }
            *handle = key;
            return CoreStatus.Ok;
        } catch {
            return CoreStatus.InternalError;
        }
    }

    /// Reads a private report. An OK reply contains the offer revision, then
    /// held form, key action, whether it is deferred and redacted offer JSON.
    /// A zero-length report rechecks the current Space and page assignment.
    [UnmanagedCallersOnly(EntryPoint = "ohm_host_login_report_v2", CallConvs = [typeof(CallConvCdecl)])]
    public static int HostLoginReport(ulong handle, byte* context, nuint contextLength, byte* report, nuint reportLength, OhmBuffer* offer) {
        if (offer == null) return CoreStatus.InvalidArgument;
        *offer = default;
        if (reportLength > LoginPageReport.MaximumBytes || report == null && reportLength != 0) return CoreStatus.InvalidArgument;
        if (!LoginWindows.TryGetValue(handle, out var entry)) return CoreStatus.InvalidHandle;
        var body = new ReadOnlySpan<byte>(report, (int)reportLength).ToArray();
        try {
            var current = LoginContext(entry.Window, context, contextLength);
            if (body.Length == 0) {
                if (!entry.Window.Recheck(current)) return CoreStatus.Empty;
            } else {
                using var json = JsonDocument.Parse(body);
                if (!entry.Window.Observe(current, json.RootElement, body)) return CoreStatus.Empty;
            }
            var answer = new WireWriter();
            answer.WriteUInt64(entry.Window.OfferRevision);
            answer.WriteString(entry.Window.HeldFormId);
            answer.WriteString(entry.Window.Key);
            answer.WriteBool(entry.Window.Offer?.Reoffer is not null);
            answer.WriteString(JsonSerializer.Serialize(entry.Window.Offer, HostedLoginJson.Default.HostedLoginOffer));
            *offer = Allocate(answer.WrittenSpan);
            return CoreStatus.Ok;
        } catch (Exception error) when (error is WireFormatException or JsonException) {
            return CoreStatus.InvalidMessage;
        } catch {
            return CoreStatus.InternalError;
        } finally {
            CryptographicOperations.ZeroMemory(body);
        }
    }

    /// Receives only the opaque choice. Any fill values go directly to the synchronous native sink.
    [UnmanagedCallersOnly(EntryPoint = "ohm_host_login_choose_v2", CallConvs = [typeof(CallConvCdecl)])]
    public static int HostLoginChoose(ulong handle, byte* context, nuint length, byte* choice, nint sinkContext,
        delegate* unmanaged[Cdecl]<nint, byte*, nuint, int, int, byte*, nuint, int, byte*, nuint, int*, nuint, int> sink) {
        if (sink == null) return CoreStatus.InvalidArgument;
        return ChooseHostedLogin(handle, context, length, choice, (form, formLength, reading, userIndex, user, userLength,
            passwordIndex, password, passwordLength, generated, generatedCount, _, _, _, fillsCode) => fillsCode != 0 ? CoreStatus.Empty : sink(sinkContext, form, formLength,
                reading, userIndex, user, userLength, passwordIndex, password, passwordLength, generated, generatedCount));
    }

    /// Sends a saved login's exact vault revision to the trusted native host along with the fill.
    [UnmanagedCallersOnly(EntryPoint = "ohm_host_login_choose_v3", CallConvs = [typeof(CallConvCdecl)])]
    public static int HostLoginChooseWithRevision(ulong handle, byte* context, nuint length, byte* choice, nint sinkContext,
        delegate* unmanaged[Cdecl]<nint, byte*, nuint, int, int, byte*, nuint, int, byte*, nuint, int*, nuint, byte*, byte*, long, int> sink) {
        if (sink == null) return CoreStatus.InvalidArgument;
        return ChooseHostedLogin(handle, context, length, choice, (form, formLength, reading, userIndex, user, userLength,
            passwordIndex, password, passwordLength, generated, generatedCount, id, owner, revision, fillsCode) => fillsCode != 0 ? CoreStatus.Empty : sink(sinkContext, form,
                formLength, reading, userIndex, user, userLength, passwordIndex, password, passwordLength, generated, generatedCount,
                id, owner, revision));
    }

    /// Delivers one-time codes through the same native-only field sink as logins.
    [UnmanagedCallersOnly(EntryPoint = "ohm_host_login_choose_v4", CallConvs = [typeof(CallConvCdecl)])]
    public static int HostLoginChooseWithCodes(ulong handle, byte* context, nuint length, byte* choice, nint sinkContext,
        delegate* unmanaged[Cdecl]<nint, byte*, nuint, int, int, byte*, nuint, int, byte*, nuint, int*, nuint, byte*, byte*, long, int, int> sink) {
        if (sink == null) return CoreStatus.InvalidArgument;
        return ChooseHostedLogin(handle, context, length, choice, (form, formLength, reading, userIndex, user, userLength,
            passwordIndex, password, passwordLength, fields, fieldsCount, id, owner, revision, fillsCode) => sink(sinkContext, form,
                formLength, reading, userIndex, user, userLength, passwordIndex, password, passwordLength, fields, fieldsCount,
                id, owner, revision, fillsCode));
    }

    [UnmanagedCallersOnly(EntryPoint = "ohm_host_login_choose_v5", CallConvs = [typeof(CallConvCdecl)])]
    public static int HostLoginChooseWithAddresses(ulong handle, byte* context, nuint length, byte* choice, nint sinkContext,
        delegate* unmanaged[Cdecl]<nint, byte*, nuint, int, int, byte*, nuint, int, byte*, nuint, int*, nuint, byte*, byte*, long, int, int> sink,
        delegate* unmanaged[Cdecl]<nint, byte*, nuint, int, int, byte*, nuint, int> addressSink) =>
        ChooseHostedAutofill(handle, context, length, choice, sinkContext, sink, addressSink, cardVerified: false);

    [UnmanagedCallersOnly(EntryPoint = "ohm_host_login_choose_v6", CallConvs = [typeof(CallConvCdecl)])]
    public static int HostLoginChooseWithCards(ulong handle, byte* context, nuint length, byte* choice, nint sinkContext,
        delegate* unmanaged[Cdecl]<nint, byte*, nuint, int, int, byte*, nuint, int, byte*, nuint, int*, nuint, byte*, byte*, long, int, int> sink,
        delegate* unmanaged[Cdecl]<nint, byte*, nuint, int, int, byte*, nuint, int> autofillSink, int cardVerified) =>
        ChooseHostedAutofill(handle, context, length, choice, sinkContext, sink, autofillSink, cardVerified == 1);

    private static int ChooseHostedAutofill(ulong handle, byte* context, nuint length, byte* choice, nint sinkContext,
        delegate* unmanaged[Cdecl]<nint, byte*, nuint, int, int, byte*, nuint, int, byte*, nuint, int*, nuint, byte*, byte*, long, int, int> sink,
        delegate* unmanaged[Cdecl]<nint, byte*, nuint, int, int, byte*, nuint, int> addressSink, bool cardVerified) {
        if (sink == null || addressSink == null) return CoreStatus.InvalidArgument;
        return ChooseHostedLogin(handle, context, length, choice, (form, formLength, reading, userIndex, user, userLength,
            passwordIndex, password, passwordLength, fields, count, id, owner, revision, fillsCode) => sink(sinkContext, form,
                formLength, reading, userIndex, user, userLength, passwordIndex, password, passwordLength, fields, count,
                id, owner, revision, fillsCode), DeliverAddress, cardVerified);

        LoginVaultStatus DeliverAddress(LoginFormTarget target, int focused, IReadOnlyList<AutofillValue> values) {
            byte[] form = Encoding.UTF8.GetBytes(target.FormId);
            byte[] plan = JsonSerializer.SerializeToUtf8Bytes(values, HostedAddressJson.Default.IReadOnlyListAutofillValue);
            try {
                fixed (byte* formBytes = form, planBytes = plan) {
                    return addressSink(sinkContext, formBytes, (nuint)form.Length, target.ReadingId, focused, planBytes,
                        (nuint)plan.Length) == CoreStatus.Ok ? LoginVaultStatus.Success : LoginVaultStatus.StaleRevision;
                }
            } finally {
                CryptographicOperations.ZeroMemory(plan);
            }
        }
    }

    private static int ChooseHostedLogin(ulong handle, byte* context, nuint length, byte* choice, ReceiveHostedLogin sink,
        AddressFillSink? addressSink = null, bool cardVerified = false) {
        if (choice == null) return CoreStatus.InvalidArgument;
        if (!LoginWindows.TryGetValue(handle, out var entry)) return CoreStatus.InvalidHandle;
        try {
            var contextValue = LoginContext(entry.Window, context, length);
            var choiceId = new Guid(new ReadOnlySpan<byte>(choice, 16), bigEndian: true);
            var status = entry.Window.Choose(contextValue, choiceId, (_, target, fields, username, secret, revision) => {
                byte[] formId = Encoding.UTF8.GetBytes(target.FormId);
                byte[] account = Encoding.UTF8.GetBytes(username);
                try {
                    var fieldIndices = (fields.CodeFields?.Fields ?? fields.GeneratedFields)?.ToArray() ?? [];
                    byte* id = stackalloc byte[16];
                    byte* owner = stackalloc byte[16];
                    if (revision is not null) {
                        revision.Id.TryWriteBytes(new Span<byte>(id, 16), bigEndian: true, out int _);
                        revision.Owner.TryWriteBytes(new Span<byte>(owner, 16), bigEndian: true, out int _);
                    }
                    fixed (byte* form = formId, user = account, password = secret)
                    fixed (int* indices = fieldIndices) {
                        int delivered = sink(form, (nuint)formId.Length, target.ReadingId, fields.Username ?? -1, user,
                            (nuint)account.Length, fields.Password, password, (nuint)secret.Length, indices, (nuint)fieldIndices.Length,
                            revision is null ? null : id, revision is null ? null : owner, revision?.Revision ?? 0, fields.CodeFields is not null ? 1 : 0);
                        return delivered == CoreStatus.Ok ? LoginVaultStatus.Success : LoginVaultStatus.StaleRevision;
                    }
                } finally {
                    CryptographicOperations.ZeroMemory(account);
                }
            }, addressSink, cardVerified);
            return status == LoginVaultStatus.Success ? CoreStatus.Ok : CoreStatus.Empty;
        } catch (WireFormatException) {
            return CoreStatus.InvalidMessage;
        } catch {
            return CoreStatus.InternalError;
        }
    }

    /// The host addresses a successful renderer reply to the original window, document and saved login.
    [UnmanagedCallersOnly(EntryPoint = "ohm_host_login_confirm_fill_v1", CallConvs = [typeof(CallConvCdecl)])]
    public static int HostLoginConfirmFill(ulong handle, byte* context, nuint length, byte* id, byte* owner, long revision) {
        if (id == null || owner == null || revision <= 0) return CoreStatus.InvalidArgument;
        if (!LoginWindows.TryGetValue(handle, out var entry)) return CoreStatus.InvalidHandle;
        try {
            var version = new LoginVaultRevision(new Guid(new ReadOnlySpan<byte>(id, 16), bigEndian: true),
                new Guid(new ReadOnlySpan<byte>(owner, 16), bigEndian: true), revision);
            var status = entry.Window.ConfirmFill(LoginContext(entry.Window, context, length), version);
            return status == LoginVaultStatus.Success ? CoreStatus.Ok : CoreStatus.Empty;
        } catch (WireFormatException) {
            return CoreStatus.InvalidMessage;
        } catch {
            return CoreStatus.InternalError;
        }
    }

    /// Clears a window session (0), starts navigation (1) or releases it (2).
    [UnmanagedCallersOnly(EntryPoint = "ohm_host_login_lifecycle_v1", CallConvs = [typeof(CallConvCdecl)])]
    public static int HostLoginLifecycle(ulong handle, int change) {
        try {
            if (!LoginWindows.TryGetValue(handle, out var entry)) return CoreStatus.InvalidHandle;
            switch (change) {
                case 0: entry.Window.Clear(); break;
                case 1: entry.Window.NavigationStarted(); break;
                case 2:
                    if (LoginWindows.TryRemove(handle, out entry)) entry.Window.Dispose();
                    break;
                default: return CoreStatus.InvalidArgument;
            }
            return CoreStatus.Ok;
        } catch {
            return CoreStatus.InternalError;
        }
    }

    #endregion

    #region Actions - Credential context

    private static LoginPageContext LoginContext(HostedLoginWindow window, byte* bytes, nuint length) {
        if (bytes == null || length is 0 or > 2048) throw new WireFormatException("Invalid host credential context.");
        var reader = new WireReader(new ReadOnlySpan<byte>(bytes, (int)length).ToArray());
        Guid pageId = reader.ReadGuid();
        var frame = new ContentFrame(reader.ReadString(), reader.ReadBool(), reader.ReadString(), reader.ReadString(), reader.ReadInt32(),
            reader.ReadBool(), reader.ReadDouble(), reader.ReadDouble());
        bool trusted = reader.ReadBool();
        reader.EnsureEnd();
        // Only a host that has checked the active window, origin and scope
        // calls this lane. Protected Spaces require a separate native receipt.
        return new(window.WindowId, pageId, frame, IsForeground: true, HasPrivateCredentialChannel: true,
            PasswordsHandledElsewhere: false, HasTrustedInput: trusted, NoProtectedSpaceGrants);
    }

    private static void ForgetLoginWindows(ulong app) {
        foreach (var entry in LoginWindows) {
            if (entry.Value.App == app && LoginWindows.TryRemove(entry.Key, out var removed)) removed.Window.Dispose();
        }
    }

    #endregion
}
