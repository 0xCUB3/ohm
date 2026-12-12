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

internal sealed record HostedAddressRow(AddressRecord Record, string Revision, string Title, string Detail);
internal sealed record HostedAddressCountry(string Code, string Name);
internal sealed record HostedAddressList(IReadOnlyList<HostedAddressRow> Rows, IReadOnlyList<HostedAddressCountry> Countries,
    string DefaultCountry);

[JsonSourceGenerationOptions(PropertyNamingPolicy = JsonKnownNamingPolicy.CamelCase, RespectNullableAnnotations = true)]
[JsonSerializable(typeof(HostedAddressList))]
[JsonSerializable(typeof(AddressRecord))]
[JsonSerializable(typeof(IReadOnlyList<AutofillValue>))]
internal sealed partial class HostedAddressJson : JsonSerializerContext;

public static unsafe partial class Exports {
    #region Actions - Native address settings

    /// Address records cross this ABI only in a call from the native Settings panel.
    [UnmanagedCallersOnly(EntryPoint = "ohm_host_addresses_list_v1", CallConvs = [typeof(CallConvCdecl)])]
    public static int HostAddressesList(ulong handle, byte* search, nuint length, nint context,
        delegate* unmanaged[Cdecl]<nint, byte*, nuint, int> receive) {
        if (length > 4096 || search == null && length != 0 || receive == null) return CoreStatus.InvalidArgument;
        if (!LoginWindows.TryGetValue(handle, out var entry) || entry.Window.Addresses is not { } addresses) return CoreStatus.InvalidHandle;
        try {
            string filter = Encoding.UTF8.GetString(new ReadOnlySpan<byte>(search, (int)length));
            var status = addresses.List(filter, out var records);
            if (status != LoginVaultStatus.Success) return AddressStatus(status);
            var countries = Country.All.Select(country => new HostedAddressCountry(country.Code, AddressPresentation.CountryName(country)))
                .OrderBy(country => country.Name, StringComparer.CurrentCultureIgnoreCase).ToArray();
            var list = new HostedAddressList([.. records.Select(entry => new HostedAddressRow(entry.Record,
                entry.Revision.ToString(CultureInfo.InvariantCulture), AddressPresentation.Title(entry.Record),
                AddressPresentation.OneLine(entry.Record)))], countries, Country.Coded(RegionInfo.CurrentRegion.TwoLetterISORegionName)?.Code ?? "");
            byte[] bytes = JsonSerializer.SerializeToUtf8Bytes(list, HostedAddressJson.Default.HostedAddressList);
            try {
                fixed (byte* value = bytes) return receive(context, value, (nuint)bytes.Length);
            } finally {
                CryptographicOperations.ZeroMemory(bytes);
            }
        } catch {
            return CoreStatus.InternalError;
        }
    }

    [UnmanagedCallersOnly(EntryPoint = "ohm_host_address_save_v1", CallConvs = [typeof(CallConvCdecl)])]
    public static int HostAddressSave(ulong handle, long revision, byte* record, nuint length) {
        if (record == null || length is 0 or > 32768 || revision < 0) return CoreStatus.InvalidArgument;
        if (!LoginWindows.TryGetValue(handle, out var entry) || entry.Window.Addresses is not { } addresses) return CoreStatus.InvalidHandle;
        try {
            var address = JsonSerializer.Deserialize(new ReadOnlySpan<byte>(record, (int)length), HostedAddressJson.Default.AddressRecord);
            return address is null || address.StreetLines.Any(line => line is null)
                ? CoreStatus.InvalidArgument : AddressStatus(addresses.Save(address, revision));
        } catch (JsonException) {
            return CoreStatus.InvalidMessage;
        } catch {
            return CoreStatus.InternalError;
        }
    }

    [UnmanagedCallersOnly(EntryPoint = "ohm_host_address_delete_v1", CallConvs = [typeof(CallConvCdecl)])]
    public static int HostAddressDelete(ulong handle, byte* id, long revision) {
        if (id == null || revision <= 0) return CoreStatus.InvalidArgument;
        if (!LoginWindows.TryGetValue(handle, out var entry) || entry.Window.Addresses is not { } addresses) return CoreStatus.InvalidHandle;
        try {
            return AddressStatus(addresses.Delete(new Guid(new ReadOnlySpan<byte>(id, 16), bigEndian: true), revision));
        } catch {
            return CoreStatus.InternalError;
        }
    }

    private static int AddressStatus(LoginVaultStatus status) => status == LoginVaultStatus.Success ? CoreStatus.Ok : CoreStatus.Empty;

    #endregion
}
