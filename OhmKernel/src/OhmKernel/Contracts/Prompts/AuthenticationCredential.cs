namespace OhmKernel.Contracts;

/// A user name and password for an HTTP challenge. It describes itself
/// without either, so no log, failure message or record that holds it, such
/// as the answer or the engine command it rides in, can carry them.
public sealed record AuthenticationCredential([property: Sensitive] string Username, [property: Sensitive] string Password) {
    #region Actions - Description

    public override string ToString() => "AuthenticationCredential { <redacted> }";

    #endregion
}
