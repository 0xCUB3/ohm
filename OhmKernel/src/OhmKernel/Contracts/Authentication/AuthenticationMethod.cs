namespace OhmKernel.Contracts;

/// The scheme an authentication challenge asks for, and how Ohm answers it:
/// with its own credential prompt, with a credential the system already holds,
/// or by leaving it to the system. A method travels as its index in `All`, so
/// `All` is append-only.
public sealed class AuthenticationMethod {
    #region Static Variables

    public static readonly AuthenticationMethod HttpBasic = new(name: "httpBasic", promptsForCredentials: true, usesSystemCredential: false);
    public static readonly AuthenticationMethod HttpDigest = new(name: "httpDigest", promptsForCredentials: true, usesSystemCredential: false);
    /// Any scheme Ohm leaves to the system, such as a server trust or a
    /// client certificate challenge.
    public static readonly AuthenticationMethod Other = new(name: "other", promptsForCredentials: false, usesSystemCredential: false);
    public static readonly AuthenticationMethod HttpNtlm = new(name: "httpNtlm", promptsForCredentials: true, usesSystemCredential: false);
    /// Negotiate, which the system answers with a Kerberos ticket it holds or
    /// a single sign-on extension gets. A typed password can't answer it.
    public static readonly AuthenticationMethod HttpNegotiate = new(name: "httpNegotiate", promptsForCredentials: false, usesSystemCredential: true);

    public static IReadOnlyList<AuthenticationMethod> All { get; } = [HttpBasic, HttpDigest, Other, HttpNtlm, HttpNegotiate];

    #endregion

    #region Variables

    public string Name { get; }

    /// Ohm answers the challenge with its own prompt for a username and
    /// password; otherwise the system handles it.
    public bool PromptsForCredentials { get; }

    /// Only a credential the system holds, or gets itself, answers the
    /// challenge. Without one, Ohm steps aside so the server's next scheme
    /// can ask.
    public bool UsesSystemCredential { get; }

    #endregion

    #region Constructors

    private AuthenticationMethod(string name, bool promptsForCredentials, bool usesSystemCredential) {
        Name = name;
        PromptsForCredentials = promptsForCredentials;
        UsesSystemCredential = usesSystemCredential;
    }

    #endregion

    #region Actions - Lookup

    public static AuthenticationMethod? Named(string? name) => All.FirstOrDefault(method => method.Name == name);

    #endregion
}
