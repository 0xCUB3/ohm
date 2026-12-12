namespace OhmKernel.Application;

internal sealed partial class SqliteConnection {
    #region Static Variables

    private static string LoginVaultColumns =>
        $"id, owner, revision, kind, schema_version, CASE WHEN length(envelope) <= {LoginVaultCipher.MaximumEnvelopeBytes} THEN envelope END";

    #endregion

    #region Actions - Vault schema

    internal bool IsEmptyVaultFile() => Query("SELECT 1 FROM sqlite_master LIMIT 1", statement => {
        int result = Sqlite.sqlite3_step(statement);
        if (result == Sqlite.Done) return true;
        return result == Sqlite.Row ? false : throw Failure(result);
    });

    internal void CreateLoginVault(LoginVaultHeader header) {
        Execute($"""
            CREATE TABLE vault_key (slot INTEGER PRIMARY KEY CHECK (slot = 0),
                vault_id TEXT NOT NULL, wrapping INTEGER NOT NULL, wrapped_key BLOB NOT NULL, key_check BLOB NOT NULL);
            CREATE TABLE vault_record (id TEXT PRIMARY KEY NOT NULL, owner TEXT NOT NULL,
                revision INTEGER NOT NULL, kind INTEGER NOT NULL, schema_version INTEGER NOT NULL, envelope BLOB NOT NULL);
            CREATE INDEX vault_owner ON vault_record(owner);
            PRAGMA user_version = {LoginVault.FileVersion};
            """);
        Insert("INSERT INTO vault_key VALUES (0, ?, ?, ?, ?)", statement => {
            Bind(statement, 1, Spelling(header.Id));
            Checked(Sqlite.sqlite3_bind_int64(statement, 2, header.Wrapping));
            Checked(Sqlite.BindBlob(statement, 3, header.WrappedKey));
            Checked(Sqlite.BindBlob(statement, 4, header.KeyCheck));
        });
    }

    internal LoginVaultHeader? ReadLoginVault() => Query<LoginVaultHeader?>(
        $"""
        SELECT vault_id, wrapping, CASE WHEN length(wrapped_key) <= {LoginVault.MaximumWrappedKeyBytes} THEN wrapped_key END,
            CASE WHEN length(key_check) = {LoginVaultCipher.NonceBytes + LoginVaultCipher.TagBytes} THEN key_check END
        FROM vault_key WHERE slot = 0
        """, statement => {
            int result = Sqlite.sqlite3_step(statement);
            if (result == Sqlite.Done) return null;
            if (result != Sqlite.Row) throw Failure(result);
            return new(Identity(statement, 0) ?? Guid.Empty, Sqlite.sqlite3_column_int(statement, 1),
                Sqlite.ColumnBlob(statement, 2), Sqlite.ColumnBlob(statement, 3));
        });

    #endregion

    #region Actions - Vault rows

    internal LoginVaultRow? ReadLoginRow(Guid id) => Query($"SELECT {LoginVaultColumns} FROM vault_record WHERE id = ?", statement => {
        Bind(statement, 1, Spelling(id));
        int result = Sqlite.sqlite3_step(statement);
        if (result == Sqlite.Done) return null;
        return result == Sqlite.Row ? LoginRow(statement) : throw Failure(result);
    });

    internal bool VisitLoginRows(Guid owner, Func<LoginVaultRow, bool> visit) =>
        VisitVaultRows(owner, null, visit);

    internal bool VisitAutofillRows(LoginVaultRecordKind kind, Func<LoginVaultRow, bool> visit) =>
        VisitVaultRows(Guid.Empty, kind, visit);

    private bool VisitVaultRows(Guid owner, LoginVaultRecordKind? kind, Func<LoginVaultRow, bool> visit) =>
        Query($"SELECT {LoginVaultColumns} FROM vault_record WHERE owner = ?{(kind is null ? "" : " AND kind = ?")} ORDER BY id", statement => {
            Bind(statement, 1, Spelling(owner));
            if (kind is { } recordKind) Checked(Sqlite.sqlite3_bind_int64(statement, 2, (int)recordKind));
            while (true) {
                int result = Sqlite.sqlite3_step(statement);
                if (result == Sqlite.Done) return true;
                if (result != Sqlite.Row) throw Failure(result);
                if (!visit(LoginRow(statement))) return false;
            }
        });

    internal bool CanAddLogin(Guid owner, int count = 1) =>
        Query("SELECT count(*) FROM vault_record WHERE owner = ?", statement => {
            Bind(statement, 1, Spelling(owner));
            int result = Sqlite.sqlite3_step(statement);
            return result == Sqlite.Row ? Sqlite.sqlite3_column_int64(statement, 0) + count <= LoginVault.MaximumRecordsPerSpace
                : throw Failure(result);
        });

    private static LoginVaultRow LoginRow(nint statement) => new(
        new(Identity(statement, 0) ?? Guid.Empty, Identity(statement, 1) ?? Guid.Empty, Sqlite.sqlite3_column_int64(statement, 2)),
        (LoginVaultRecordKind)Sqlite.sqlite3_column_int(statement, 3), Sqlite.sqlite3_column_int(statement, 4),
        Sqlite.ColumnBlob(statement, 5));

    internal void AddLogin(LoginVaultRevision version, byte[] envelope) =>
        AddVaultRow(version, LoginVaultRecordKind.WebLogin, envelope);

    internal void AddVaultRow(LoginVaultRevision version, LoginVaultRecordKind kind, byte[] envelope) =>
        Insert("INSERT INTO vault_record (owner, revision, kind, schema_version, envelope, id) VALUES (?, ?, ?, ?, ?, ?)",
            statement => BindVaultRow(statement, version, kind, envelope));

    internal void ReplaceLogin(LoginVaultRevision version, byte[] envelope) =>
        ReplaceVaultRow(version, LoginVaultRecordKind.WebLogin, envelope);

    internal void ReplaceVaultRow(LoginVaultRevision version, LoginVaultRecordKind kind, byte[] envelope) =>
        Insert("UPDATE vault_record SET owner = ?, revision = ?, kind = ?, schema_version = ?, envelope = ? WHERE id = ?",
            statement => BindVaultRow(statement, version, kind, envelope));

    internal void RemoveLogin(Guid id) =>
        Insert("DELETE FROM vault_record WHERE id = ?", statement => Bind(statement, 1, Spelling(id)));

    private void BindVaultRow(nint statement, LoginVaultRevision version, LoginVaultRecordKind kind, byte[] envelope) {
        Bind(statement, 1, Spelling(version.Owner));
        Checked(Sqlite.sqlite3_bind_int64(statement, 2, version.Revision));
        Checked(Sqlite.sqlite3_bind_int64(statement, 3, (int)kind));
        Checked(Sqlite.sqlite3_bind_int64(statement, 4, LoginVaultCipher.Schema));
        Checked(Sqlite.BindBlob(statement, 5, envelope));
        Bind(statement, 6, Spelling(version.Id));
    }

    #endregion
}
