using System.Security.Cryptography;

using OhmKernel.Application;

namespace OhmKernel.Tests;

/// A disposable synthetic profile with test key protection that runs on every platform.
internal sealed class LoginVaultProfile : IDisposable {
    #region Variables

    internal ILoginVaultProtection Protection { get; }
    internal string Root { get; } = Directory.CreateTempSubdirectory("ohm-login-vault-").FullName;
    internal string FilePath => Path.Combine(Root, LoginVault.FileName);
    internal LoginVault Vault { get; }

    #endregion

    #region Constructors

    internal LoginVaultProfile(Action? beforeUnwrap = null) {
        Protection = new TestProtection(beforeUnwrap);
        Vault = Reopen();
    }

    #endregion

    #region Actions - Vault

    internal LoginVault Reopen() => new(Root, Protection);

    internal SqliteConnection Connect() => SqliteConnection.Open(FilePath, Sqlite.OpenReadWrite);

    public void Dispose() => Directory.Delete(Root, recursive: true);

    #endregion

    #region Types

    private sealed class TestProtection(Action? beforeUnwrap) : ILoginVaultProtection {
        #region Static Variables

        private const int NonceBytes = 12;
        private const int TagBytes = 16;
        private static readonly byte[] WrappingKey = SHA256.HashData("synthetic vault test protector"u8);

        #endregion

        #region Variables

        public bool IsAvailable => true;

        #endregion

        #region Actions - Protection

        public LoginVaultStatus Wrap(ReadOnlySpan<byte> key, out byte[] wrapped) {
            wrapped = new byte[NonceBytes + TagBytes + key.Length];
            var nonce = wrapped.AsSpan(0, NonceBytes);
            RandomNumberGenerator.Fill(nonce);
            using var cipher = new AesGcm(WrappingKey, TagBytes);
            cipher.Encrypt(nonce, key, wrapped.AsSpan(NonceBytes + TagBytes), wrapped.AsSpan(NonceBytes, TagBytes));
            return LoginVaultStatus.Success;
        }

        public LoginVaultStatus Unwrap(ReadOnlySpan<byte> wrapped, Span<byte> key) {
            beforeUnwrap?.Invoke();
            if (wrapped.Length != NonceBytes + TagBytes + key.Length) return LoginVaultStatus.BadRecord;
            using var cipher = new AesGcm(WrappingKey, TagBytes);
            try {
                cipher.Decrypt(wrapped[..NonceBytes], wrapped[(NonceBytes + TagBytes)..], wrapped.Slice(NonceBytes, TagBytes), key);
                return LoginVaultStatus.Success;
            } catch (AuthenticationTagMismatchException) {
                return LoginVaultStatus.BadRecord;
            }
        }

        #endregion
    }

    #endregion
}
