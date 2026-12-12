namespace OhmKernel.Application;

/// Wraps a profile's vault key. The caller owns and clears the plaintext key buffer.
internal interface ILoginVaultProtection {
    #region Variables

    bool IsAvailable { get; }

    #endregion

    #region Abstract Methods

    LoginVaultStatus Wrap(ReadOnlySpan<byte> key, out byte[] wrapped);
    LoginVaultStatus Unwrap(ReadOnlySpan<byte> wrapped, Span<byte> key);

    #endregion
}

internal sealed class UnavailableLoginVaultProtection : ILoginVaultProtection {
    #region Variables

    public bool IsAvailable => false;

    #endregion

    #region Actions - Protection

    public LoginVaultStatus Wrap(ReadOnlySpan<byte> key, out byte[] wrapped) {
        wrapped = [];
        return LoginVaultStatus.Unavailable;
    }

    public LoginVaultStatus Unwrap(ReadOnlySpan<byte> wrapped, Span<byte> key) =>
        LoginVaultStatus.Unavailable;

    #endregion
}
