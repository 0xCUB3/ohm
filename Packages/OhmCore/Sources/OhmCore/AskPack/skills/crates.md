Check Rust crate versions and dependencies; read API docs on docs.rs.

# Skill: crates.io (`crates.io`, `docs.rs`)
- crates.io renders client-side; prefer `crates.io/api/v1/crates/<name>` JSON for max stable version, downloads, and repository.
- Versions: `/crates/<name>/versions`; dependencies: `/crates/<name>/<version>/dependencies`.
- API docs: `docs.rs/<crate>/latest/<crate_name>/`; search a crate's docs with `?search=<term>`.
