using System.Security.Cryptography;

using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

public sealed class LoginVaultTests {
    #region Static Variables

    private static readonly LoginVaultDescriptor Descriptor =
        new(new("https", "login.example", 443), "test-account@example.invalid", "Example account", 11, 12, 13, 12);

    #endregion

    #region Actions - Persistence

    [Fact]
    public void AnEditMayKeepAMovedDuplicateButCannotAddAnOverlappingSite() {
        using var profile = new LoginVaultProfile();
        var firstOwner = Guid.NewGuid();
        var secondOwner = Guid.NewGuid();
        var secondSite = Descriptor.Origin with { Host = "second.example" };
        var password = "invented password"u8.ToArray();
        var first = Assert.IsType<LoginVaultRevision>(profile.Vault.Create(firstOwner, Descriptor, password).Version);
        var second = Assert.IsType<LoginVaultRevision>(profile.Vault.Create(secondOwner,
            Descriptor with { AdditionalSites = [secondSite] }, password).Version);
        Assert.Equal(LoginVaultStatus.Success, profile.Vault.Move(second, firstOwner).Status);

        Assert.Equal(LoginVaultStatus.Success, profile.Vault.Edit(first, [firstOwner],
            (descriptor, _) => descriptor with { Notes = "Updated notes" }, password));
        var edited = first with { Revision = first.Revision + 1 };
        Assert.Equal(LoginVaultStatus.StaleRevision, profile.Vault.Edit(edited, [firstOwner],
            (descriptor, _) => descriptor with { AdditionalSites = [secondSite] }, password));
        Assert.Equal(LoginVaultStatus.Success, profile.Vault.Read(edited, (descriptor, _) => {
            Assert.Equal("Updated notes", descriptor.Notes);
            Assert.Empty(descriptor.Sites);
            return LoginVaultStatus.Success;
        }));
    }

    [Fact]
    public void AReopenedVaultAuthenticatesTheDescriptorAndPasswordAndKeepsBothOffDisk() {
        using var profile = new LoginVaultProfile();
        var owner = Guid.NewGuid();
        var saved = profile.Vault.Create(owner, Descriptor, "invented password"u8.ToArray());
        Assert.Equal(LoginVaultStatus.Success, saved.Status);
        var version = Assert.IsType<LoginVaultRevision>(saved.Version);
        var reopened = profile.Reopen();
        Assert.Equal(LoginVaultStatus.Success, reopened.Read(version, (descriptor, password) => {
            Assert.Equal(Descriptor, descriptor);
            Assert.True(password.SequenceEqual("invented password"u8));
            return LoginVaultStatus.Success;
        }));
        Assert.Empty(reopened.Inventory([Guid.NewGuid()]).Entries);
        var inventory = reopened.Inventory([owner]);
        Assert.Equal(LoginVaultStatus.Success, inventory.Status);
        Assert.Equal(new LoginVaultEntry(version, Descriptor), Assert.Single(inventory.Entries));
        foreach (string file in Directory.EnumerateFiles(profile.Root)) {
            var bytes = File.ReadAllBytes(file).AsSpan();
            Assert.Equal(-1, bytes.IndexOf("invented password"u8));
            Assert.Equal(-1, bytes.IndexOf("test-account@example.invalid"u8));
            Assert.Equal(-1, bytes.IndexOf("login.example"u8));
        }
    }

    [Theory]
    [InlineData(0)]
    [InlineData(LoginVaultCipher.NonceBytes)]
    [InlineData(LoginVaultCipher.NonceBytes + LoginVaultCipher.TagBytes + 1)]
    public void ACorruptEnvelopeStaysBesideReadableRecords(int offset) {
        using var profile = new LoginVaultProfile();
        var owner = Guid.NewGuid();
        var first = Assert.IsType<LoginVaultRevision>(profile.Vault.Create(owner, Descriptor, "first"u8.ToArray()).Version);
        var second = Assert.IsType<LoginVaultRevision>(profile.Vault.Create(owner, Descriptor, "second"u8.ToArray()).Version);
        using (var database = profile.Connect()) {
            var damaged = Assert.IsType<LoginVaultRow>(database.ReadLoginRow(first.Id));
            damaged.Envelope[offset] ^= 0x80;
            database.ReplaceLogin(first, damaged.Envelope);
        }

        var reopened = profile.Reopen();
        Assert.Equal(LoginVaultStatus.BadRecord, reopened.Read(first, MustNotOpen));
        Assert.Equal(LoginVaultStatus.BadRecord, reopened.Update(first, Descriptor, "replacement"u8.ToArray()).Status);
        Assert.Equal(LoginVaultStatus.BadRecord, reopened.Move(first, Guid.NewGuid()).Status);
        var inventory = reopened.Inventory([owner]);
        Assert.Equal(LoginVaultStatus.Success, inventory.Status);
        Assert.Contains(new LoginVaultEntry(first, null), inventory.Entries);
        Assert.Contains(new LoginVaultEntry(second, Descriptor), inventory.Entries);
        Assert.Equal(LoginVaultStatus.Success, reopened.Delete(first));
        Assert.Equal(second, Assert.Single(reopened.Inventory([owner]).Entries).Version);
    }

    [Fact]
    public void AuthenticatedRowsCannotBeReassignedOrSwappedAcrossRecordIdentities() {
        using var profile = new LoginVaultProfile();
        var first = Assert.IsType<LoginVaultRevision>(profile.Vault.Create(Guid.NewGuid(), Descriptor, "first"u8.ToArray()).Version);
        var second = Assert.IsType<LoginVaultRevision>(profile.Vault.Create(first.Owner, Descriptor, "second"u8.ToArray()).Version);
        var reassigned = first with { Owner = Guid.NewGuid() };
        var revised = second with { Revision = second.Revision + 1 };
        using (var database = profile.Connect()) {
            var firstEnvelope = Assert.IsType<LoginVaultRow>(database.ReadLoginRow(first.Id)).Envelope;
            var secondEnvelope = Assert.IsType<LoginVaultRow>(database.ReadLoginRow(second.Id)).Envelope;
            database.ReplaceLogin(first, secondEnvelope);
            database.ReplaceLogin(second, firstEnvelope);
            Assert.Equal(LoginVaultStatus.BadRecord, profile.Vault.Read(first, MustNotOpen));
            Assert.Equal(LoginVaultStatus.BadRecord, profile.Vault.Read(second, MustNotOpen));
            database.ReplaceLogin(reassigned, firstEnvelope);
            database.ReplaceLogin(revised, secondEnvelope);
        }
        Assert.Equal(LoginVaultStatus.BadRecord, profile.Vault.Read(reassigned, MustNotOpen));
        Assert.Equal(LoginVaultStatus.BadRecord, profile.Vault.Read(revised, MustNotOpen));
    }

    [Fact]
    public void AWholeVaultCopyOpensButItsRowsCannotOpenUnderAnotherVaultId() {
        using var profile = new LoginVaultProfile();
        using var copy = new LoginVaultProfile();
        using var other = new LoginVaultProfile();
        var owner = Guid.NewGuid();
        var original = Assert.IsType<LoginVaultRevision>(profile.Vault.Create(owner, Descriptor, "invented"u8.ToArray()).Version);
        File.Copy(profile.FilePath, copy.FilePath);
        Assert.Equal(LoginVaultStatus.Success, copy.Vault.Read(original, (descriptor, password) => {
            Assert.Equal(Descriptor, descriptor);
            Assert.True(password.SequenceEqual("invented"u8));
            return LoginVaultStatus.Success;
        }));

        LoginVaultHeader header;
        LoginVaultRow row;
        using (var database = copy.Connect()) {
            header = Assert.IsType<LoginVaultHeader>(database.ReadLoginVault());
            row = Assert.IsType<LoginVaultRow>(database.ReadLoginRow(original.Id));
        }
        // Give the second vault the same key so only its authenticated identity distinguishes the rows.
        Span<byte> key = stackalloc byte[LoginVaultCipher.KeyBytes];
        try {
            Assert.Equal(LoginVaultStatus.Success, copy.Protection.Unwrap(header.WrappedKey, key));
            using var aes = new AesGcm(key, LoginVaultCipher.TagBytes);
            var otherId = Guid.NewGuid();
            var cipher = new LoginVaultCipher(aes, otherId);
            using var database = SqliteConnection.Open(other.FilePath, Sqlite.OpenReadWrite | Sqlite.OpenCreate);
            database.CreateLoginVault(header with { Id = otherId, KeyCheck = cipher.SealKeyCheck(header.Wrapping) });
            database.AddLogin(row.Version, row.Envelope);
        } finally {
            CryptographicOperations.ZeroMemory(key);
        }

        var inventory = other.Vault.Inventory([owner]);
        Assert.Equal(LoginVaultStatus.Success, inventory.Status);
        Assert.Equal(new LoginVaultEntry(original, null), Assert.Single(inventory.Entries));
        Assert.Equal(LoginVaultStatus.BadRecord, other.Vault.Read(original, MustNotOpen));
    }

    [Fact]
    public void ADamagedKeyDoesNotResetTheVault() {
        using var profile = new LoginVaultProfile();
        var owner = Guid.NewGuid();
        var original = Assert.IsType<LoginVaultRevision>(profile.Vault.Create(owner, Descriptor, "invented"u8.ToArray()).Version);

        using (var database = profile.Connect()) database.Execute("UPDATE vault_key SET wrapped_key = randomblob(length(wrapped_key))");
        Assert.Equal(LoginVaultStatus.BadRecord, profile.Vault.Create(owner, Descriptor, "different"u8.ToArray()).Status);
        using var kept = profile.Connect();
        Assert.NotNull(kept.ReadLoginVault());
        Assert.Equal(original, Assert.IsType<LoginVaultRow>(kept.ReadLoginRow(original.Id)).Version);
    }

    #endregion

    #region Actions - Revisions

    [Fact]
    public async Task CompetingWritersUseOneRevisionAndMoveReencryptsTheSameRecord() {
        using var profile = new LoginVaultProfile();
        var owner = Guid.NewGuid();
        var created = Assert.IsType<LoginVaultRevision>(profile.Vault.Create(owner, Descriptor, "first"u8.ToArray()).Version);
        byte[] original;
        using (var database = profile.Connect())
            original = Assert.IsType<LoginVaultRow>(database.ReadLoginRow(created.Id)).Envelope;
        var writes = await Task.WhenAll(
            Task.Run(() => profile.Reopen().Update(created, Descriptor, "replacement"u8.ToArray())),
            Task.Run(() => profile.Reopen().Update(created, Descriptor, "replacement"u8.ToArray())));
        var updated = Assert.IsType<LoginVaultRevision>(Assert.Single(writes, write => write.Status == LoginVaultStatus.Success).Version);
        Assert.Single(writes, write => write.Status == LoginVaultStatus.StaleRevision);
        Assert.Equal(created with { Revision = 2 }, updated);

        var destination = Guid.NewGuid();
        var moved = Assert.IsType<LoginVaultRevision>(profile.Vault.Move(updated, destination).Version);
        Assert.Equal(updated with { Owner = destination, Revision = 3 }, moved);
        using (var database = profile.Connect()) {
            var envelope = Assert.IsType<LoginVaultRow>(database.ReadLoginRow(created.Id)).Envelope;
            Assert.False(original.AsSpan(0, LoginVaultCipher.NonceBytes).SequenceEqual(envelope.AsSpan(0, LoginVaultCipher.NonceBytes)));
        }
        Assert.Empty(profile.Vault.Inventory([owner]).Entries);
        Assert.Equal(LoginVaultStatus.StaleRevision, profile.Vault.Delete(updated));
        Assert.Equal(LoginVaultStatus.Success, profile.Vault.Read(moved, (descriptor, password) => {
            Assert.Equal(Descriptor, descriptor);
            Assert.True(password.SequenceEqual("replacement"u8));
            return LoginVaultStatus.Success;
        }));
        Assert.Equal(LoginVaultStatus.Success, profile.Vault.Delete(moved));
        Assert.Equal(LoginVaultStatus.StaleRevision, profile.Vault.Read(moved, MustNotOpen));
    }

    [Fact]
    public void FirstSaveMatchesAccountsByCanonicalCompositionAndOriginInsideTheWrite() {
        using var profile = new LoginVaultProfile();
        Guid first = Guid.NewGuid(), second = Guid.NewGuid();
        var login = Descriptor with { Username = "Tést" };
        Assert.Equal(LoginVaultStatus.Success, profile.Vault.Create(first, login, "invented"u8.ToArray()).Status);
        var sameAccount = login with { Username = "te\u0301st" };
        Assert.Equal(LoginVaultStatus.StaleRevision,
            profile.Vault.Create(second, sameAccount, "different"u8.ToArray(), [first, second], default).Status);
        Assert.Empty(profile.Vault.Inventory([second]).Entries);
        Assert.Equal(LoginVaultStatus.Success, profile.Vault.Create(second,
            sameAccount with { Origin = login.Origin with { Port = 8443 } }, "different"u8.ToArray(), [first, second], default).Status);
    }

    [Fact]
    public void UnavailableAndCancelledOperationsDoNotInitializeTheFile() {
        using var profile = new LoginVaultProfile();
        var owner = Guid.NewGuid();
        var unavailable = new LoginVault(profile.Root, new UnavailableLoginVaultProtection());
        Assert.Equal(LoginVaultStatus.Unavailable, unavailable.Create(owner, Descriptor, "invented"u8.ToArray()).Status);
        Assert.Equal(LoginVaultStatus.Cancelled,
            profile.Vault.Create(owner, Descriptor, "invented"u8.ToArray(), new CancellationToken(canceled: true)).Status);
        Assert.False(File.Exists(profile.FilePath));
    }

    private static LoginVaultStatus MustNotOpen(LoginVaultDescriptor descriptor, ReadOnlySpan<byte> password) =>
        throw new InvalidOperationException("The record should not have opened.");

    #endregion

    #region Actions - Platform protection

    [WindowsFact]
    public void WindowsVaultReadsItsLoginAfterTheProfileMoves() {
        var temporary = Directory.CreateTempSubdirectory("ohm-login-vault-");
        try {
            string originalRoot = temporary.CreateSubdirectory("original").FullName;
            string movedRoot = Path.Combine(temporary.FullName, "moved");
            var vault = new LoginVault(originalRoot, new WindowsLoginVaultProtection());
            var saved = vault.Create(Guid.NewGuid(), Descriptor, "invented password"u8.ToArray());
            Assert.Equal(LoginVaultStatus.Success, saved.Status);
            var original = Assert.IsType<LoginVaultRevision>(saved.Version);

            Directory.Move(originalRoot, movedRoot);

            var reopened = new LoginVault(movedRoot, new WindowsLoginVaultProtection());
            Assert.Equal(LoginVaultStatus.Success, reopened.Read(original, (descriptor, password) => {
                Assert.Equal(Descriptor, descriptor);
                Assert.True(password.SequenceEqual("invented password"u8));
                return LoginVaultStatus.Success;
            }));
        } finally {
            temporary.Delete(recursive: true);
        }
    }

    [WindowsFact]
    public void UserDpapiWrapsAndUnwrapsAKey() {
        var protection = new WindowsLoginVaultProtection();
        Span<byte> key = stackalloc byte[LoginVaultCipher.KeyBytes];
        Span<byte> reopened = stackalloc byte[LoginVaultCipher.KeyBytes];
        try {
            RandomNumberGenerator.Fill(key);
            Assert.Equal(LoginVaultStatus.Success, protection.Wrap(key, out var wrapped));
            Assert.False(key.SequenceEqual(wrapped));
            Assert.Equal(LoginVaultStatus.Success, protection.Unwrap(wrapped, reopened));
            Assert.True(key.SequenceEqual(reopened));
        } finally {
            CryptographicOperations.ZeroMemory(key);
            CryptographicOperations.ZeroMemory(reopened);
        }
    }

    #endregion

    #region Types

    private sealed class WindowsFactAttribute : FactAttribute {
        #region Constructors

        public WindowsFactAttribute() {
            if (!OperatingSystem.IsWindows()) Skip = "Requires Windows user DPAPI.";
        }

        #endregion
    }

    #endregion
}
