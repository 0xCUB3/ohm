using OhmKernel.Application;

namespace OhmKernel.Contracts;

/// How Ohm answers one HTTP authentication challenge. No username or
/// password crosses: a challenge is its method, whether a proxy asks, how many
/// attempts the server has refused, and whether the system holds, or can get
/// itself, a credential for a method only such a credential answers. Proxy and non-HTTP challenges
/// keep the system's handling. Basic, Digest and NTLM prompt until the server
/// has refused three attempts, then cancel. Negotiate is the system's on a
/// first attempt it holds a ticket for, or a single sign-on extension can get
/// one for; otherwise Ohm steps aside so the server's next scheme, such as
/// NTLM, can ask.
public sealed record ChallengeHandling(AuthenticationMethod Method, bool IsProxy, int PreviousFailureCount, bool HasSystemCredential)
    : StandaloneQuery<ChallengeHandled> {
    #region Static Variables

    internal const int MaximumCredentialAttempts = 3;

    #endregion

    #region Variables

    internal AuthenticationHandling Handling {
        get {
            ArgumentNullException.ThrowIfNull(Method);
            if (IsProxy) return AuthenticationHandling.PerformDefaultHandling;
            if (Method.PromptsForCredentials)
                return PreviousFailureCount < MaximumCredentialAttempts
                    ? AuthenticationHandling.PromptForCredentials : AuthenticationHandling.Cancel;
            if (Method.UsesSystemCredential)
                return PreviousFailureCount == 0 && HasSystemCredential
                    ? AuthenticationHandling.PerformDefaultHandling : AuthenticationHandling.TryNextScheme;
            return AuthenticationHandling.PerformDefaultHandling;
        }
    }

    #endregion

    #region Actions - Answering

    internal override ChallengeHandled Answer(StandaloneContext context) => new(Handling);

    #endregion
}
