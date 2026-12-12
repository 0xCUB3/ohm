using System.Globalization;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

using OhmKernel.Application;
using OhmKernel.Contracts;
using OhmKernel.Domain;

namespace OhmKernel.Native;

#region Types

internal sealed record HostedCardRow(Guid Id, string Revision, string Title, string Detail);
internal sealed record HostedCardBillingAddress(Guid Id, string Label);
internal sealed record HostedCardList(IReadOnlyList<HostedCardRow> Rows, IReadOnlyList<HostedCardBillingAddress> Addresses);
internal sealed record HostedCardDetails(string Network, bool IsValid);

#endregion

[JsonSourceGenerationOptions(PropertyNamingPolicy = JsonKnownNamingPolicy.CamelCase, RespectNullableAnnotations = true)]
[JsonSerializable(typeof(HostedCardList))]
[JsonSerializable(typeof(HostedCardDetails))]
internal sealed partial class HostedCardJson : JsonSerializerContext;

public static unsafe partial class Exports {
    #region Actions - Native payment card settings

    [UnmanagedCallersOnly(EntryPoint = "ohm_host_cards_list_v1", CallConvs = [typeof(CallConvCdecl)])]
    public static int HostCardsList(ulong handle, byte* search, nuint length, nint context,
        delegate* unmanaged[Cdecl]<nint, byte*, nuint, int> receive) {
        if (length > 4096 || search == null && length != 0 || receive == null) return CoreStatus.InvalidArgument;
        if (!LoginWindows.TryGetValue(handle, out var entry) || entry.Window.Cards is not { } cards) return CoreStatus.InvalidHandle;
        try {
            string filter = Encoding.UTF8.GetString(new ReadOnlySpan<byte>(search, (int)length));
            if (cards.List(filter, out var records, out var addresses) != LoginVaultStatus.Success) return CoreStatus.Empty;
            var list = new HostedCardList([.. records.Select(card => new HostedCardRow(card.Id,
                    card.Revision.ToString(CultureInfo.InvariantCulture), card.Title, card.Detail))],
                [.. AddressPresentation.Search(addresses, "").Select(address => new HostedCardBillingAddress(address.Record.Id,
                    AddressPresentation.Title(address.Record)))]);
            return DeliverCardJson(JsonSerializer.SerializeToUtf8Bytes(list, HostedCardJson.Default.HostedCardList), context, receive);
        } catch {
            return CoreStatus.InternalError;
        }
    }

    /// Called by the protected native editor only after device verification.
    [UnmanagedCallersOnly(EntryPoint = "ohm_host_card_read_v1", CallConvs = [typeof(CallConvCdecl)])]
    public static int HostCardRead(ulong handle, byte* id, long revision, nint context,
        delegate* unmanaged[Cdecl]<nint, byte*, nuint, int> receive) {
        if (id == null || revision <= 0 || receive == null) return CoreStatus.InvalidArgument;
        if (!LoginWindows.TryGetValue(handle, out var entry) || entry.Window.Cards is not { } cards) return CoreStatus.InvalidHandle;
        try {
            if (cards.Read(new Guid(new ReadOnlySpan<byte>(id, 16), bigEndian: true), revision, out var card)
                != LoginVaultStatus.Success || card is null) return CoreStatus.Empty;
            return DeliverCardJson(JsonSerializer.SerializeToUtf8Bytes(card, CardVaultJson.Default.CardRecord), context, receive);
        } catch {
            return CoreStatus.InternalError;
        }
    }

    [UnmanagedCallersOnly(EntryPoint = "ohm_host_card_details_v1", CallConvs = [typeof(CallConvCdecl)])]
    public static int HostCardDetails(ulong handle, byte* text, nuint length, nint context,
        delegate* unmanaged[Cdecl]<nint, byte*, nuint, int> receive) {
        if (length > 256 || text == null && length != 0 || receive == null) return CoreStatus.InvalidArgument;
        if (!LoginWindows.TryGetValue(handle, out var entry) || entry.Window.Cards is null) return CoreStatus.InvalidHandle;
        try {
            var number = CardNumber.Read(Encoding.UTF8.GetString(new ReadOnlySpan<byte>(text, (int)length)));
            string network = number is { Digits.Length: >= CardRecord.MinimumNumberDigits } ? number.Network.DisplayName : "";
            var details = new HostedCardDetails(network, number?.IsValid == true);
            return DeliverCardJson(JsonSerializer.SerializeToUtf8Bytes(details, HostedCardJson.Default.HostedCardDetails), context, receive);
        } catch {
            return CoreStatus.InternalError;
        }
    }

    [UnmanagedCallersOnly(EntryPoint = "ohm_host_card_save_v1", CallConvs = [typeof(CallConvCdecl)])]
    public static int HostCardSave(ulong handle, long revision, byte* record, nuint length) {
        if (record == null || length is 0 or > 32768 || revision < 0) return CoreStatus.InvalidArgument;
        if (!LoginWindows.TryGetValue(handle, out var entry) || entry.Window.Cards is not { } cards) return CoreStatus.InvalidHandle;
        try {
            var card = JsonSerializer.Deserialize(new ReadOnlySpan<byte>(record, (int)length), CardVaultJson.Default.CardRecord);
            return card is null ? CoreStatus.InvalidArgument : AddressStatus(cards.Save(card, revision));
        } catch (JsonException) {
            return CoreStatus.InvalidMessage;
        } catch {
            return CoreStatus.InternalError;
        }
    }

    [UnmanagedCallersOnly(EntryPoint = "ohm_host_card_delete_v1", CallConvs = [typeof(CallConvCdecl)])]
    public static int HostCardDelete(ulong handle, byte* id, long revision) {
        if (id == null || revision <= 0) return CoreStatus.InvalidArgument;
        if (!LoginWindows.TryGetValue(handle, out var entry) || entry.Window.Cards is not { } cards) return CoreStatus.InvalidHandle;
        try {
            return AddressStatus(cards.Delete(new Guid(new ReadOnlySpan<byte>(id, 16), bigEndian: true), revision));
        } catch {
            return CoreStatus.InternalError;
        }
    }

    private static int DeliverCardJson(byte[] bytes, nint context, delegate* unmanaged[Cdecl]<nint, byte*, nuint, int> receive) {
        try {
            fixed (byte* value = bytes) return receive(context, value, (nuint)bytes.Length);
        } finally {
            CryptographicOperations.ZeroMemory(bytes);
        }
    }

    #endregion
}
