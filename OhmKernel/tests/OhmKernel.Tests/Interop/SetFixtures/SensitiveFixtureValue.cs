namespace OhmKernel.Contracts;

public sealed record SensitiveFixtureValue([property: Sensitive] string Secret) {
    #region Actions - Description

    public override string ToString() => "<redacted>";

    #endregion
}
