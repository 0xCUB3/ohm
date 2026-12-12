namespace OhmKernel.Contracts;

/// The localized words the Mac shows for this part of its extensions interface.
/// Members travel by index, so `All` is append-only.
public sealed class ExtensionSettingsLabel {
    #region Static Variables

    /// `BrowserExtensionSettingsPane.swift:88`. String Catalog key.
    public static readonly ExtensionSettingsLabel Installed = new(name: "installed",
        text: "Installed");

    /// `BrowserExtensionSettingsPane.swift:92`. Absent from the String Catalog.
    public static readonly ExtensionSettingsLabel Empty = new(name: "empty",
        text: "No extensions");

    /// `BrowserExtensionSettingsPane.swift:55`. Absent from the String Catalog.
    public static readonly ExtensionSettingsLabel Add = new(name: "add",
        text: "Add extensions");

    /// `BrowserExtensionSettingsPane.swift:57`. Absent from the String Catalog.
    public static readonly ExtensionSettingsLabel Store = new(name: "store",
        text: "Open Chrome Web Store");

    /// `BrowserExtensionSettingsPane.swift:58`. Absent from the String Catalog.
    public static readonly ExtensionSettingsLabel Manager = new(name: "manager",
        text: "Chromium Extension Manager");

    /// `BrowserExtensionSettingsPane.swift:62`. Absent from the String Catalog.
    public static readonly ExtensionSettingsLabel Shortcuts = new(name: "shortcuts",
        text: "Shortcuts…");

    /// `BrowserExtensionSettingsPane.swift:122`. String Catalog key.
    public static readonly ExtensionSettingsLabel Copy = new(name: "copy",
        text: "Install a copy in other spaces");

    /// `BrowserExtensionSettingsPane.swift:125`. Absent from the String Catalog.
    public static readonly ExtensionSettingsLabel Permissions = new(name: "permissions",
        text: "Permissions and Website Access");

    /// `BrowserExtensionSettingsPane.swift:131`. Absent from the String Catalog.
    public static readonly ExtensionSettingsLabel ManagePermissions = new(name: "managePermissions",
        text: "Manage Permissions in Chromium");

    /// `BrowserExtensionSettingsPane.swift:133`. String Catalog key.
    public static readonly ExtensionSettingsLabel Options = new(name: "options",
        text: "Extension Settings");

    /// `BrowserExtensionSettingsPane.swift:136`. String Catalog key.
    public static readonly ExtensionSettingsLabel Remove = new(name: "remove",
        text: "Remove Extension");

    /// `BrowserExtensionSettingsPane.swift:151`. Absent from the String Catalog.
    public static readonly ExtensionSettingsLabel StoreSource = new(name: "storeSource",
        text: "From Chrome Web Store");

    /// `BrowserExtensionSettingsPane.swift:156`. String Catalog key.
    public static readonly ExtensionSettingsLabel Enabled = new(name: "enabled",
        text: "%@ Enabled");

    /// `BrowserSpaceGroupSections.swift:13`. String Catalog key.
    public static readonly ExtensionSettingsLabel Shared = new(name: "shared",
        text: "Shared by %@’s Sub-Spaces.");

    /// Every label, in wire order.
    public static IReadOnlyList<ExtensionSettingsLabel> All { get; } = [Installed, Empty, Add, Store, Manager, Shortcuts, Copy, Permissions, ManagePermissions, Options, Remove, StoreSource, Enabled, Shared];

    #endregion

    #region Variables

    /// The label's stable name.
    public string Name { get; }

    /// The Mac's English text and its String Catalog key.
    [Localized(AllowsFormat = true)]
    public string Text { get; }

    #endregion

    #region Constructors

    private ExtensionSettingsLabel(string name, string text) {
        Name = name;
        Text = text;
    }

    #endregion

    #region Actions - Lookup

    /// The label whose stable name matches `name`, if there is one.
    public static ExtensionSettingsLabel? Named(string? name) => All.FirstOrDefault(label => label.Name == name);

    #endregion
}
