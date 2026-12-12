using System.Text;

using OhmKernel.Contracts;

namespace OhmKernel.Application;

internal sealed partial class LoginManagement {
    #region Variables

    private LoginImportReview? importReview;

    #endregion

    #region Actions - Files

    internal LoginFileSpace? FileSpace(Guid id, bool importing) {
        lock (app.Gate) {
            var workspace = Workspace();
            if (!ShowsSettings() || workspace?.Current.ViewedSpace(id) is not { } space || !CanOpen(workspace, space)
                || importing && !space.Settings.CredentialPreferences.IsEnabled) return null;
            return new(id, space.ProfileId, space.Settings.Name, CredentialExportFile.Named(space.Settings.Name, "Space"));
        }
    }

    internal CredentialExportFile? Export(Guid space, Guid profile, IReadOnlyList<LoginVaultRevision> selection) {
        lock (app.Gate) {
            if (FileSpace(space, importing: false) is not { } destination || destination.Profile != profile) return null;
            var requested = selection.Where(record => record.Owner == space).ToHashSet();
            if (selection.Count != 0 && requested.Count == 0) return null;
            var credentials = new List<ExportedCredential>();
            bool failed = false;
            var status = vault.VisitLogins([space], (revision, descriptor, password) => {
                if (selection.Count != 0 && !requested.Remove(revision)) return;
                if (descriptor is null) {
                    failed = true;
                    return;
                }
                if (descriptor.HttpAuthentication is not null) {
                    failed |= selection.Count != 0;
                    return;
                }
                credentials.Add(new(revision.Id, descriptor.Origin, descriptor.Username, descriptor.DisplayName,
                    Encoding.UTF8.GetString(password), descriptor.Notes ?? "", descriptor.OneTimeCodeLink));
            });
            return status == LoginVaultStatus.Success && !failed && requested.Count == 0 && credentials.Count > 0
                ? CredentialExportFile.Of(new(credentials, destination.Name, "Space")) : null;
        }
    }

    internal LoginImportPreview? PreviewImport(Guid space, Guid profile, byte[] document) {
        lock (app.Gate) {
            importReview = null;
            if (FileSpace(space, importing: true) is not { } destination || destination.Profile != profile) return null;
            var existing = new List<ExistingCredential>();
            var inventory = new List<LoginVaultRevision>();
            bool unreadable = false;
            var status = vault.VisitLogins([space], (revision, descriptor, password) => {
                inventory.Add(revision);
                unreadable |= descriptor is null;
                if (descriptor is { HttpAuthentication: null })
                    existing.Add(new(revision.Id, descriptor.Origin, descriptor.Username, true, descriptor.UpdatedAt,
                        descriptor.LastUsedAt, Encoding.UTF8.GetString(password), descriptor.Notes, descriptor.OneTimeCodeLink));
            });
            if (status != LoginVaultStatus.Success || unreadable)
                return Failed("Ohm couldn’t read this Space’s passwords.");
            try {
                importReview = LoginImportReview.Open(destination, document, existing, inventory);
                return importReview.Preview();
            } catch (Rejected error) when (error.Rejection is InvalidCredentialFile invalid) {
                return Failed(invalid.Flaw.Message);
            }

            LoginImportPreview Failed(string message) => new(null, destination.Name, "", [], 0, [], [], message);
        }
    }

    internal LoginVaultStatus CompareImport(Guid id, int accountRow, ShowImportPassword show) {
        lock (app.Gate) {
            if (importReview is not { } review || review.Id != id) return LoginVaultStatus.NoOffer;
            if (FileSpace(review.Space.Id, importing: true)?.Profile != review.Space.Profile) return LoginVaultStatus.NoOffer;
            return review.Compare(vault, accountRow, show);
        }
    }

    internal LoginImportResult? CommitImport(Guid id, IReadOnlyList<int> rows) {
        lock (app.Gate) {
            if (importReview is not { } review || review.Id != id) return null;
            importReview = null;
            if (FileSpace(review.Space.Id, importing: true)?.Profile != review.Space.Profile) return null;
            return review.Apply(vault, rows, app.Clock.Now.ToUnixTimeMilliseconds() / 1000d);
        }
    }

    internal void CancelImport() {
        lock (app.Gate) importReview = null;
    }

    #endregion
}
