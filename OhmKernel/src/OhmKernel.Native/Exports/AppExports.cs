using System.Collections.Concurrent;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;

using OhmKernel.Application;
using OhmKernel.Contracts;

namespace OhmKernel.Native;

/// A byte buffer the core allocated for the caller, released with `ohm_buffer_free`.
[StructLayout(LayoutKind.Sequential)]
public unsafe struct OhmBuffer {
    public byte* Bytes;
    public nuint Length;
}

public static unsafe partial class Exports {
    #region Static Variables

    private static readonly ConcurrentDictionary<ulong, OhmApp> Apps = new();
    private static readonly ConcurrentDictionary<ulong, byte> DestroyingApps = new();
    private static readonly ConcurrentDictionary<nint, byte> SensitiveBuffers = new();
    /// Answers the queries that read no state, which need no app.
    private static readonly StandaloneAnswers Standalone = new();

    private static int sensitiveBufferCount;

    #endregion

    #region Actions - Native exports

    [UnmanagedCallersOnly(EntryPoint = "ohm_app_create", CallConvs = [typeof(CallConvCdecl)])]
    public static int AppCreate(byte* fingerprint, nuint length, byte* configuration, nuint configurationLength,
        ulong* app, OhmBuffer* rejection) {
        if (app == null) return CoreStatus.InvalidArgument;
        *app = 0;
        return Configured(fingerprint, length, configuration, configurationLength, rejection, settings => {
            var created = new OhmApp(settings);
            var id = checked((ulong)Interlocked.Increment(ref nextHandle));
            if (!Apps.TryAdd(id, created)) {
                created.Dispose();
                return CoreStatus.InternalError;
            }
            *app = id;
            ManagedHeap.CollectSoon();
            return CoreStatus.Ok;
        });
    }

    /// Replaces the session file in the configured directory with its
    /// recovery checkpoint. No app may have the directory open.
    [UnmanagedCallersOnly(EntryPoint = "ohm_app_restore", CallConvs = [typeof(CallConvCdecl)])]
    public static int AppRestore(byte* fingerprint, nuint length, byte* configuration, nuint configurationLength,
        OhmBuffer* rejection) =>
        Configured(fingerprint, length, configuration, configurationLength, rejection, settings => {
            OhmApp.RestoreRecoveryCheckpoint(settings);
            return CoreStatus.Ok;
        });

    /// Saves what the app's session file still owes and closes it. Keeps the
    /// handle registered while `Dispose` runs so a final wake (such as
    /// `StorageFailed` announced while flushing storage) can still drain before
    /// the wake callback is cleared and the handle is removed.
    [UnmanagedCallersOnly(EntryPoint = "ohm_app_destroy", CallConvs = [typeof(CallConvCdecl)])]
    public static int AppDestroy(ulong app) {
        try {
            if (!DestroyingApps.TryAdd(app, 0)) return CoreStatus.InvalidHandle;
            try {
                if (!Apps.TryGetValue(app, out var ohm)) return CoreStatus.InvalidHandle;
                try {
                    ForgetEngines(app);
                    ForgetLoginWindows(app);
                    ohm.Dispose();
                } finally {
                    ohm.SetWake(null);
                    Apps.TryRemove(app, out _);
                }
            } finally {
                DestroyingApps.TryRemove(app, out _);
            }
            return CoreStatus.Ok;
        } catch { return CoreStatus.InternalError; }
    }

    /// A desktop host frame went away. Any cleanup it had left is published
    /// to the surviving interfaces in the same format as an intent's answer.
    [UnmanagedCallersOnly(EntryPoint = "ohm_desktop_frame_removed", CallConvs = [typeof(CallConvCdecl)])]
    public static int DesktopFrameRemoved(ulong app, byte* window, OhmBuffer* output) {
        if (output == null) return CoreStatus.InvalidArgument;
        *output = default;
        if (window == null) return CoreStatus.InvalidArgument;
        if (!Apps.TryGetValue(app, out var ohm)) return CoreStatus.InvalidHandle;
        var writer = WireWriter.Rent();
        bool sensitive = false;
        try {
            if (!Guid.TryParseExact(Marshal.PtrToStringUTF8((nint)window), "D", out var windowId))
                return CoreStatus.InvalidArgument;
            var changes = ohm.TransientFrameRemoved(windowId);
            sensitive = HasSensitiveChange(changes);
            WriteChanges(writer, changes);
            *output = Allocate(writer.WrittenSpan, sensitive);
            return CoreStatus.Ok;
        } catch {
            return CoreStatus.InternalError;
        } finally {
            writer.Return(sensitive);
        }
    }

    /// Checks or publishes a desktop frame handoff on the browser thread.
    [UnmanagedCallersOnly(EntryPoint = "ohm_desktop_handoff_page_v1", CallConvs = [typeof(CallConvCdecl)])]
    public static int DesktopHandoffPage(ulong app, byte* page, byte* source, byte* destination, int commit,
        OhmBuffer* output) {
        if (output == null) return CoreStatus.InvalidArgument;
        *output = default;
        if (!Apps.TryGetValue(app, out var ohm)) return CoreStatus.InvalidHandle;
        WireWriter? writer = null;
        bool sensitive = false;
        try {
            if (!Guid.TryParseExact(Marshal.PtrToStringUTF8((nint)page), "D", out var pageId)
                || !Guid.TryParseExact(Marshal.PtrToStringUTF8((nint)source), "D", out var sourceId)
                || !Guid.TryParseExact(Marshal.PtrToStringUTF8((nint)destination), "D", out var destinationId))
                return CoreStatus.InvalidArgument;
            if (commit == 0) {
                ohm.CheckShownPageHandoff(pageId, sourceId, destinationId);
                return CoreStatus.Ok;
            }
            writer = WireWriter.Rent();
            var changes = ohm.CommitShownPageHandoff(pageId, sourceId, destinationId);
            sensitive = HasSensitiveChange(changes);
            WriteChanges(writer, changes);
            *output = Allocate(writer.WrittenSpan, sensitive);
            return CoreStatus.Ok;
        } catch (Rejected rejected) {
            writer ??= WireWriter.Rent();
            if (sensitive) writer.Clear();
            else writer.Reset();
            sensitive = true;
            ContractCodec.WriteRejection(writer, rejected.Rejection);
            *output = Allocate(writer.WrittenSpan, sensitive: true);
            return CoreStatus.Rejected;
        } catch {
            return CoreStatus.InternalError;
        } finally {
            writer?.Return(sensitive);
        }
    }

    [UnmanagedCallersOnly(EntryPoint = "ohm_app_set_wake", CallConvs = [typeof(CallConvCdecl)])]
    public static int AppSetWake(ulong app, delegate* unmanaged[Cdecl]<nint, void> callback, nint context) {
        try {
            if (!Apps.TryGetValue(app, out var ohm)) return CoreStatus.InvalidHandle;
            var function = (nint)callback;
            ohm.SetWake(function == 0 ? null : () => Wake(function, context));
            return CoreStatus.Ok;
        } catch { return CoreStatus.InternalError; }
    }

    [UnmanagedCallersOnly(EntryPoint = "ohm_app_end_turn", CallConvs = [typeof(CallConvCdecl)])]
    public static int AppEndTurn(ulong app) {
        try {
            if (!Apps.TryGetValue(app, out var ohm)) return CoreStatus.InvalidHandle;
            ohm.EndTurn();
            return CoreStatus.Ok;
        } catch { return CoreStatus.InternalError; }
    }

    [UnmanagedCallersOnly(EntryPoint = "ohm_app_settle_sync", CallConvs = [typeof(CallConvCdecl)])]
    public static int AppSettleSync(ulong app) {
        try {
            if (!Apps.TryGetValue(app, out var ohm)) return CoreStatus.InvalidHandle;
            ohm.SettleSync();
            return CoreStatus.Ok;
        } catch { return CoreStatus.InternalError; }
    }

    [UnmanagedCallersOnly(EntryPoint = "ohm_app_drain", CallConvs = [typeof(CallConvCdecl)])]
    public static int AppDrain(ulong app, OhmBuffer* output) {
        if (output == null) return CoreStatus.InvalidArgument;
        *output = default;
        try {
            if (!Apps.TryGetValue(app, out var ohm)) return CoreStatus.InvalidHandle;
            var changes = ohm.Drain();
            bool sensitive = HasSensitiveChange(changes);
            var writer = WireWriter.Rent();
            try {
                WriteChanges(writer, changes);
                *output = Allocate(writer.WrittenSpan, sensitive);
                return CoreStatus.Ok;
            } finally {
                writer.Return(sensitive);
            }
        } catch { return CoreStatus.InternalError; }
    }

    [UnmanagedCallersOnly(EntryPoint = "ohm_app_dispatch", CallConvs = [typeof(CallConvCdecl)])]
    public static int AppDispatch(ulong app, byte* intent, nuint length, OhmBuffer* output) {
        if (output == null) return CoreStatus.InvalidArgument;
        *output = default;
        if (!Apps.TryGetValue(app, out var ohm)) return CoreStatus.InvalidHandle;
        return Run(intent, length, output, dispatchTarget: ohm, queryTarget: null);
    }

    [UnmanagedCallersOnly(EntryPoint = "ohm_app_query", CallConvs = [typeof(CallConvCdecl)])]
    public static int AppQuery(ulong app, byte* query, nuint length, OhmBuffer* output) {
        if (output == null) return CoreStatus.InvalidArgument;
        *output = default;
        if (!Apps.TryGetValue(app, out var ohm)) return CoreStatus.InvalidHandle;
        return Run(query, length, output, dispatchTarget: null, queryTarget: ohm);
    }

    /// The address of the app's content filter slot, for an engine binding that
    /// checks each request itself with `ohm_content_filter_slot_check`, which
    /// the core's library exports beside this. The first call compiles the
    /// filter on a worker; until it is in force the slot allows every request.
    [UnmanagedCallersOnly(EntryPoint = "ohm_app_content_filter_slot", CallConvs = [typeof(CallConvCdecl)])]
    public static int AppContentFilterSlot(ulong app, nint* slot) {
        if (slot == null) return CoreStatus.InvalidArgument;
        *slot = 0;
        try {
            if (!Apps.TryGetValue(app, out var ohm)) return CoreStatus.InvalidHandle;
            *slot = ohm.ContentFilterSlot();
            return CoreStatus.Ok;
        } catch {
            return CoreStatus.InternalError;
        }
    }

    /// Answers a query that reads no state without an app, for a host that
    /// has none yet or asks from code that holds none.
    [UnmanagedCallersOnly(EntryPoint = "ohm_core_answer", CallConvs = [typeof(CallConvCdecl)])]
    public static int CoreAnswer(byte* fingerprint, nuint fingerprintLength, byte* query, nuint length, OhmBuffer* output) {
        if (output == null) return CoreStatus.InvalidArgument;
        *output = default;
        if (fingerprint == null && fingerprintLength != 0) return CoreStatus.InvalidArgument;
        if (fingerprintLength != (nuint)ContractCodec.Fingerprint.Length
            || !new ReadOnlySpan<byte>(fingerprint, (int)fingerprintLength).SequenceEqual(ContractCodec.Fingerprint))
            return CoreStatus.VersionMismatch;
        return Run(query, length, output, dispatchTarget: null, queryTarget: Standalone);
    }

    /// Clears a sensitive buffer's bytes before it releases them, since an
    /// answer may hold passwords the core read or wrote for the caller.
    [UnmanagedCallersOnly(EntryPoint = "ohm_buffer_free", CallConvs = [typeof(CallConvCdecl)])]
    public static void BufferFree(OhmBuffer* buffer) {
        if (buffer == null) return;
        if (buffer->Bytes != null) {
            if (Volatile.Read(ref sensitiveBufferCount) != 0 && SensitiveBuffers.TryRemove((nint)buffer->Bytes, out _)) {
                Interlocked.Decrement(ref sensitiveBufferCount);
                NativeMemory.Clear(buffer->Bytes, buffer->Length);
            }
            NativeMemory.Free(buffer->Bytes);
        }
        *buffer = default;
    }

    #endregion

    #region Actions - Messages

    /// Checks the schema fingerprint, decodes one `AppConfiguration` and runs
    /// `body` with it, answering the encoded rejection with REJECTED.
    private static int Configured(byte* fingerprint, nuint length, byte* configuration, nuint configurationLength,
        OhmBuffer* rejection, Func<AppConfiguration, int> body) {
        if (rejection == null) return CoreStatus.InvalidArgument;
        *rejection = default;
        if (fingerprint == null && length != 0 || configuration == null && configurationLength != 0) return CoreStatus.InvalidArgument;
        if (configurationLength > MessageLimitAttribute.DefaultBytes) return CoreStatus.LimitExceeded;
        try {
            if (length != (nuint)ContractCodec.Fingerprint.Length
                || !new ReadOnlySpan<byte>(fingerprint, (int)length).SequenceEqual(ContractCodec.Fingerprint))
                return CoreStatus.VersionMismatch;
            AppConfiguration settings;
            var reader = WireReader.Rent(configuration, (int)configurationLength);
            try {
                settings = Finished(ContractCodec.ReadAppConfiguration(reader), reader);
            } finally {
                reader.Return();
            }
            try {
                return body(settings);
            } catch (Rejected refused) {
                var writer = WireWriter.Rent();
                try {
                    ContractCodec.WriteRejection(writer, refused.Rejection);
                    *rejection = Allocate(writer.WrittenSpan, sensitive: true);
                    return CoreStatus.Rejected;
                } finally {
                    writer.Return(clear: true);
                }
            }
        } catch (WireFormatException) {
            return CoreStatus.InvalidMessage;
        } catch {
            return CoreStatus.InternalError;
        }
    }

    /// Decodes one message, runs it and hands the caller the encoded answer, or
    /// the encoded rejection with REJECTED. A message longer than its type's
    /// limit, which its leading tag names, is refused before it is read.
    private static int Call(ulong app, byte* input, nuint length, OhmBuffer* output, Func<int, int> maximumBytes,
        Action<OhmApp, WireReader, WireWriter> run) {
        if (output == null) return CoreStatus.InvalidArgument;
        *output = default;
        if (!Apps.TryGetValue(app, out var ohm)) return CoreStatus.InvalidHandle;
        if (input == null && length != 0) return CoreStatus.InvalidArgument;
        int tag = WireReader.PeekTag(new ReadOnlySpan<byte>(input, (int)Math.Min(length, (nuint)WireReader.MaximumTagBytes)));
        if (length > (nuint)maximumBytes(tag)) return CoreStatus.LimitExceeded;
        var reader = WireReader.Rent(input, (int)length);
        var writer = WireWriter.Rent();
        bool sensitive = false;
        try {
            try {
                run(ohm, reader, writer);
            } catch (Rejected rejected) {
                writer.Reset();
                sensitive = true;
                ContractCodec.WriteRejection(writer, rejected.Rejection);
                *output = Allocate(writer.WrittenSpan, sensitive: true);
                return CoreStatus.Rejected;
            }
            *output = Allocate(writer.WrittenSpan, sensitive: false);
            return CoreStatus.Ok;
        } catch (WireFormatException) {
            return CoreStatus.InvalidMessage;
        } catch {
            return CoreStatus.InternalError;
        } finally {
            reader.Return();
            writer.Return(sensitive);
        }
    }

    /// Decodes one message directly from caller memory and runs it. The
    /// pooled writer is zeroed before reuse whenever the message or answer may
    /// carry secrets, and returned buffers carrying secrets are cleared on free.
    private static int Run(byte* input, nuint length, OhmBuffer* output, OhmApp? dispatchTarget, IQueryAnswers? queryTarget) {
        if (input == null && length != 0) return CoreStatus.InvalidArgument;
        int tag = WireReader.PeekTag(new ReadOnlySpan<byte>(input, (int)Math.Min(length, (nuint)WireReader.MaximumTagBytes)));
        int maximumBytes = dispatchTarget is not null
            ? ContractCodec.MaximumIntentBytes(tag)
            : ContractCodec.MaximumQueryBytes(tag);
        if (length > (nuint)maximumBytes) return CoreStatus.LimitExceeded;
        var reader = WireReader.Rent(input, (int)length);
        var writer = WireWriter.Rent();
        bool sensitive = false;
        try {
            try {
                if (dispatchTarget is not null) {
                    var message = Finished(ContractCodec.ReadIntent(reader), reader);
                    sensitive = IsSensitiveIntent(message);
                    var changes = dispatchTarget.Send(message);
                    sensitive |= HasSensitiveChange(changes);
                    WriteChanges(writer, changes);
                } else {
                    var message = Finished(ContractCodec.ReadQuery(reader), reader);
                    sensitive = IsSensitiveQuery(message);
                    ContractCodec.WriteAnswer(writer, queryTarget!, message);
                }
            } catch (Rejected rejected) {
                if (sensitive) writer.Clear();
                else writer.Reset();
                sensitive = true;
                ContractCodec.WriteRejection(writer, rejected.Rejection);
                *output = Allocate(writer.WrittenSpan, sensitive: true);
                return CoreStatus.Rejected;
            }
            *output = Allocate(writer.WrittenSpan, sensitive);
            return CoreStatus.Ok;
        } catch (WireFormatException) {
            return CoreStatus.InvalidMessage;
        } catch {
            return CoreStatus.InternalError;
        } finally {
            reader.Return();
            writer.Return(sensitive);
        }
    }

    /// Whether an intent or its response may carry passwords, authentication
    /// answers, vault data, sync secrets or private prompt input.
    internal static bool IsSensitiveIntent(Intent intent) => intent is
        AnswerAuthentication
        or AnswerDownloadDestination
        or AnswerScriptDialog
        or AnswerWindowPrompt
        or BeginUnlockingSpace
        or ConfigureCloudSync
        or FinishUnlockingSpace
        or ImportFilterBackup
        or ImportReviewedSpaces
        or ImportSpaces
        or IncludeImportPasswords
        or InitializeStoredSession
        or MergePeerSyncRecords
        or MergeSyncRecords
        or ReviewImport
        or SetCredentialPreferences
        or SetSyncPart
        or SettleCloudOverwrite;

    /// Whether a query or its answer may carry passwords, vault entries,
    /// one-time codes, autofill secrets, card details, sync secrets or
    /// prompt state.
    internal static bool IsSensitiveQuery(object query) => query is
        AddressFill
        or AuthenticationSource
        or AutofillCapture
        or CardDetails
        or CardFill
        or CredentialAccess
        or CredentialCapture
        or CredentialExport
        or CredentialFill
        or CredentialImportPreview
        or CredentialSave
        or CredentialSaveCheck
        or CredentialSaveMatch
        or CredentialsFillingPage
        or ExportFilterBackup
        or ExportWorkspace
        or HttpAuthenticationChallengePlan
        or HttpAuthenticationSavePlan
        or ImportPasswordDestinations
        or ImportPreview
        or MostRecentCredential
        or OneTimeCode
        or ParseCodeSetup
        or PasskeyAccess
        or PasswordHealth
        or PasswordImportPreview
        or PreparedPagePrompt
        or SpreadOneTimeCode
        or StrongPassword
        or SyncJournalManifest
        or SyncPartsKeptHere
        or WindowPromptQueue;

    /// Whether any change in a batch wraps a sensitive intent.
    internal static bool HasSensitiveChange(IReadOnlyList<Change> changes) {
        for (int index = 0; index < changes.Count; index++) {
            if (changes[index] is PlatformActionRequested { Action: BeginSpaceLockRemoval { Intent: var removal } }
                && IsSensitiveIntent(removal))
                return true;
            if (changes[index] is PlatformActionRequested { Action: VerifySpaceProtection { Intent: var protection } }
                && IsSensitiveIntent(protection))
                return true;
        }
        return false;
    }

    private static void Wake(nint callback, nint context) => ((delegate* unmanaged[Cdecl]<nint, void>)callback)(context);

    private static void WriteChanges(WireWriter writer, IReadOnlyList<Change> changes) {
        writer.WriteCount(changes.Count);
        foreach (var change in changes) ContractCodec.WriteChange(writer, change);
    }

    /// A decoded message must use every byte it arrived with.
    private static T Finished<T>(T message, WireReader reader) {
        reader.EnsureEnd();
        return message;
    }

    private static OhmBuffer Allocate(ReadOnlySpan<byte> bytes, bool sensitive = true) {
        var memory = (byte*)NativeMemory.Alloc((nuint)Math.Max(bytes.Length, 1));
        bytes.CopyTo(new Span<byte>(memory, bytes.Length));
        if (sensitive && bytes.Length > 0) {
            Interlocked.Increment(ref sensitiveBufferCount);
            if (!SensitiveBuffers.TryAdd((nint)memory, 0)) Interlocked.Decrement(ref sensitiveBufferCount);
        }
        return new OhmBuffer { Bytes = memory, Length = (nuint)bytes.Length };
    }

    #endregion
}
