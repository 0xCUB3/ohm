using System.Runtime.InteropServices;
using System.Security.Cryptography;

namespace OhmKernel.Application;

/// User-scoped DPAPI with fixed optional entropy for Ohm's version-one vault key wrapping.
internal sealed partial class WindowsLoginVaultProtection : ILoginVaultProtection {
    #region Static Variables

    private const uint UiForbidden = 1;
    private const int InvalidData = 13;
    private const int InvalidParameter = 87;
    private const int OperationAborted = 995;
    private const int Cancelled = 1223;
    private const int BadData = unchecked((int)0x80090005);
    private static ReadOnlySpan<byte> WrappingEntropy => "Ohm.LoginVault.UserDpapi.v1"u8;

    #endregion

    #region Variables

    public bool IsAvailable => OperatingSystem.IsWindows();

    #endregion

    #region Actions - Protection

    public unsafe LoginVaultStatus Wrap(ReadOnlySpan<byte> key, out byte[] wrapped) {
        wrapped = [];
        if (!IsAvailable) return LoginVaultStatus.Unavailable;
        fixed (byte* plaintext = key, entropy = WrappingEntropy) {
            var input = new DataBlob(key.Length, plaintext);
            var optionalEntropy = new DataBlob(WrappingEntropy.Length, entropy);
            bool success = CryptProtectData(in input, 0, in optionalEntropy, 0, 0, UiForbidden, out var output) != 0;
            int error = Marshal.GetLastPInvokeError();
            try {
                if (!success) return Failure(error, unwrapping: false);
                if (output.Bytes == null || output.Length is <= 0 or > LoginVault.MaximumWrappedKeyBytes)
                    return LoginVaultStatus.Unavailable;
                wrapped = new ReadOnlySpan<byte>(output.Bytes, output.Length).ToArray();
                return LoginVaultStatus.Success;
            } finally {
                if (output.Bytes != null) _ = LocalFree((nint)output.Bytes);
            }
        }
    }

    public unsafe LoginVaultStatus Unwrap(ReadOnlySpan<byte> wrapped, Span<byte> key) {
        if (!IsAvailable) return LoginVaultStatus.Unavailable;
        fixed (byte* ciphertext = wrapped, entropy = WrappingEntropy) {
            var input = new DataBlob(wrapped.Length, ciphertext);
            var optionalEntropy = new DataBlob(WrappingEntropy.Length, entropy);
            bool success = CryptUnprotectData(in input, 0, in optionalEntropy, 0, 0, UiForbidden, out var output) != 0;
            int error = Marshal.GetLastPInvokeError();
            try {
                if (!success) return Failure(error, unwrapping: true);
                if (output.Bytes == null || output.Length != key.Length) return LoginVaultStatus.BadRecord;
                new ReadOnlySpan<byte>(output.Bytes, output.Length).CopyTo(key);
                return LoginVaultStatus.Success;
            } finally {
                if (output.Bytes != null) {
                    if (output.Length > 0) CryptographicOperations.ZeroMemory(new Span<byte>(output.Bytes, output.Length));
                    _ = LocalFree((nint)output.Bytes);
                }
            }
        }
    }

    private static LoginVaultStatus Failure(int error, bool unwrapping) {
        if (error is Cancelled or OperationAborted) return LoginVaultStatus.Cancelled;
        return unwrapping && error is InvalidData or InvalidParameter or BadData
            ? LoginVaultStatus.BadRecord : LoginVaultStatus.Unavailable;
    }

    #endregion

    #region Actions - Win32

    [LibraryImport("crypt32.dll", SetLastError = true)]
    private static partial int CryptProtectData(in DataBlob input, nint description, in DataBlob entropy,
        nint reserved, nint prompt, uint flags, out DataBlob output);

    [LibraryImport("crypt32.dll", SetLastError = true)]
    private static partial int CryptUnprotectData(in DataBlob input, nint description, in DataBlob entropy,
        nint reserved, nint prompt, uint flags, out DataBlob output);

    [LibraryImport("kernel32.dll")]
    private static partial nint LocalFree(nint memory);

    #endregion

    #region Types

    [StructLayout(LayoutKind.Sequential)]
    private readonly unsafe struct DataBlob(int length, byte* bytes) {
        #region Variables

        public readonly int Length = length;
        public readonly byte* Bytes = bytes;

        #endregion
    }

    #endregion
}
