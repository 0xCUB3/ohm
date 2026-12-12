using System.Buffers.Binary;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Unicode;

using OhmKernel.Contracts;

namespace OhmKernel.Application;

/// The version-one vault envelope. Only authenticated payloads reach the login reader.
internal sealed class LoginVaultCipher(AesGcm cipher, Guid vaultId) {
    #region Static Variables

    internal const int KeyBytes = 32;
    internal const int NonceBytes = 12;
    internal const int TagBytes = 16;
    internal const int Schema = 1;
    internal const int MaximumPasswordBytes = 64 * 1024;
    internal const int MaximumEnvelopeBytes = 192 * 1024;

    private static readonly LoginVaultRevision KeyCheck = new(Guid.Empty, Guid.Empty, 0);

    #endregion

    #region Actions - Key check

    internal byte[] SealKeyCheck(int wrapping) => Seal([], KeyCheck, LoginVaultRecordKind.KeyCheck, wrapping);

    internal bool OpensKeyCheck(LoginVaultHeader header) => header.KeyCheck.Length == NonceBytes + TagBytes
        && Open(header.KeyCheck, [], KeyCheck, LoginVaultRecordKind.KeyCheck, header.Wrapping);

    #endregion

    #region Actions - Logins

    internal byte[] SealLogin(LoginVaultRevision version, LoginVaultDescriptor descriptor, ReadOnlySpan<byte> password) {
        byte[] encoded = JsonSerializer.SerializeToUtf8Bytes(descriptor, LoginVaultJson.Default.LoginVaultDescriptor);
        try {
            byte[] payload = new byte[sizeof(int) + encoded.Length + password.Length];
            try {
                BinaryPrimitives.WriteInt32LittleEndian(payload, encoded.Length);
                encoded.CopyTo(payload.AsSpan(sizeof(int)));
                password.CopyTo(payload.AsSpan(sizeof(int) + encoded.Length));
                return Seal(payload, version, LoginVaultRecordKind.WebLogin, Schema);
            } finally {
                CryptographicOperations.ZeroMemory(payload);
            }
        } finally {
            CryptographicOperations.ZeroMemory(encoded);
        }
    }

    internal LoginVaultStatus OpenLogin(LoginVaultRow row, OpenLogin consume) {
        if (row.Kind != LoginVaultRecordKind.WebLogin || row.Schema != Schema || row.Version.Id == Guid.Empty
            || row.Version.Owner == Guid.Empty || row.Version.Revision <= 0
            || row.Envelope.Length is <= NonceBytes + TagBytes + sizeof(int) or > MaximumEnvelopeBytes)
            return LoginVaultStatus.BadRecord;

        byte[] payload = new byte[row.Envelope.Length - NonceBytes - TagBytes];
        try {
            if (!Open(row.Envelope, payload, row.Version, row.Kind, row.Schema)) return LoginVaultStatus.BadRecord;
            int length = BinaryPrimitives.ReadInt32LittleEndian(payload);
            var body = payload.AsSpan(sizeof(int));
            if (length <= 0 || length >= body.Length || !ValidPassword(body[length..])) return LoginVaultStatus.BadRecord;
            LoginVaultDescriptor? descriptor;
            try {
                descriptor = JsonSerializer.Deserialize(body[..length], LoginVaultJson.Default.LoginVaultDescriptor);
            } catch (JsonException) {
                return LoginVaultStatus.BadRecord;
            }
            return descriptor is { IsValid: true } ? consume(descriptor, body[length..]) : LoginVaultStatus.BadRecord;
        } finally {
            CryptographicOperations.ZeroMemory(payload);
        }
    }

    internal static bool ValidPassword(ReadOnlySpan<byte> password) =>
        password.Length is > 0 and <= MaximumPasswordBytes && Utf8.IsValid(password);

    #endregion

    #region Actions - Addresses

    internal byte[] SealAddress(LoginVaultRevision version, AddressRecord address) {
        byte[] payload = JsonSerializer.SerializeToUtf8Bytes(address, AddressVaultJson.Default.AddressRecord);
        try {
            return Seal(payload, version, LoginVaultRecordKind.Address, Schema);
        } finally {
            CryptographicOperations.ZeroMemory(payload);
        }
    }

    internal AddressRecord? OpenAddress(LoginVaultRow row) {
        if (row.Kind != LoginVaultRecordKind.Address || row.Schema != Schema || row.Version.Id == Guid.Empty
            || row.Version.Owner != Guid.Empty || row.Version.Revision <= 0
            || row.Envelope.Length is <= NonceBytes + TagBytes or > MaximumEnvelopeBytes)
            return null;
        byte[] payload = new byte[row.Envelope.Length - NonceBytes - TagBytes];
        try {
            if (!Open(row.Envelope, payload, row.Version, row.Kind, row.Schema)) return null;
            var address = JsonSerializer.Deserialize(payload, AddressVaultJson.Default.AddressRecord);
            return address?.Id == row.Version.Id ? address.Validated() : null;
        } catch (Exception error) when (error is JsonException or Rejected) {
            return null;
        } finally {
            CryptographicOperations.ZeroMemory(payload);
        }
    }

    #endregion

    #region Actions - Cards

    internal byte[] SealCard(LoginVaultRevision version, CardRecord card) {
        byte[] payload = JsonSerializer.SerializeToUtf8Bytes(card, CardVaultJson.Default.CardRecord);
        try {
            return Seal(payload, version, LoginVaultRecordKind.Card, Schema);
        } finally {
            CryptographicOperations.ZeroMemory(payload);
        }
    }

    internal CardRecord? OpenCard(LoginVaultRow row) {
        if (row.Kind != LoginVaultRecordKind.Card || row.Schema != Schema || row.Version.Id == Guid.Empty
            || row.Version.Owner != Guid.Empty || row.Version.Revision <= 0
            || row.Envelope.Length is <= NonceBytes + TagBytes or > MaximumEnvelopeBytes)
            return null;
        byte[] payload = new byte[row.Envelope.Length - NonceBytes - TagBytes];
        try {
            if (!Open(row.Envelope, payload, row.Version, row.Kind, row.Schema)) return null;
            var card = JsonSerializer.Deserialize(payload, CardVaultJson.Default.CardRecord);
            return card?.Id == row.Version.Id && card.SecurityCode is null ? card.Validated() : null;
        } catch (Exception error) when (error is JsonException or Rejected) {
            return null;
        } finally {
            CryptographicOperations.ZeroMemory(payload);
        }
    }

    #endregion

    #region Actions - Encryption

    private byte[] Seal(ReadOnlySpan<byte> plaintext, LoginVaultRevision version, LoginVaultRecordKind kind, int schema) {
        byte[] envelope = new byte[NonceBytes + TagBytes + plaintext.Length];
        var nonce = envelope.AsSpan(0, NonceBytes);
        RandomNumberGenerator.Fill(nonce);
        cipher.Encrypt(nonce, plaintext, envelope.AsSpan(NonceBytes + TagBytes), envelope.AsSpan(NonceBytes, TagBytes),
            AssociatedData(version, kind, schema));
        return envelope;
    }

    private bool Open(ReadOnlySpan<byte> envelope, Span<byte> plaintext, LoginVaultRevision version, LoginVaultRecordKind kind,
        int schema) {
        try {
            cipher.Decrypt(envelope[..NonceBytes], envelope[(NonceBytes + TagBytes)..], envelope.Slice(NonceBytes, TagBytes), plaintext,
                AssociatedData(version, kind, schema));
            return true;
        } catch (AuthenticationTagMismatchException) {
            return false;
        }
    }

    private byte[] AssociatedData(LoginVaultRevision version, LoginVaultRecordKind kind, int schema) {
        // Fixed-width fields in this order: domain, vault ID, kind, record schema,
        // record ID, owner Space ID and revision.
        ReadOnlySpan<byte> domain = "Ohm.LoginVault.v1"u8;
        byte[] associated = new byte[domain.Length + 64];
        domain.CopyTo(associated);
        var fields = associated.AsSpan(domain.Length);
        vaultId.TryWriteBytes(fields, bigEndian: true, out _);
        BinaryPrimitives.WriteInt32LittleEndian(fields[16..], (int)kind);
        BinaryPrimitives.WriteInt32LittleEndian(fields[20..], schema);
        version.Id.TryWriteBytes(fields[24..], bigEndian: true, out _);
        version.Owner.TryWriteBytes(fields[40..], bigEndian: true, out _);
        BinaryPrimitives.WriteInt64LittleEndian(fields[56..], version.Revision);
        return associated;
    }

    #endregion
}
