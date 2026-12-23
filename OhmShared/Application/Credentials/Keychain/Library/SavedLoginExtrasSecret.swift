/// What a login keeps beside its password, as the secret of an item of its own.
struct SavedLoginExtrasSecret: Codable {
    let notes: String?
    let codeLink: String?
}
