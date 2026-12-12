namespace OhmKernel.Contracts;

/// The server as the prompt names it, or null when the challenge has no host
/// and the platform names Ohm itself.
public sealed record AuthenticationSourceLabel(string? Label);

/// How the challenge is answered.
public sealed record ChallengeHandled(AuthenticationHandling Handling);

/// How one authentication challenge is answered. `TryNextScheme` declines the
/// challenge's scheme so the server's next one, if it offers another, can ask.
public enum AuthenticationHandling { PromptForCredentials, PerformDefaultHandling, Cancel, TryNextScheme }
