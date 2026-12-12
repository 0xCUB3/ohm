namespace OhmKernel.Contracts;

/// How a platform presents, saves and answers for downloads.
internal sealed class DownloadRules {
    #region Variables

    /// The byte-size unit convention this platform uses for file sizes
    /// (decimal on Apple platforms, binary on Windows). The core's own rule.
    internal ByteSizeStyle ByteSizeStyle { get; }

    /// What the question whether to go on with a dangerous download says the
    /// system does with the finished file: macOS quarantines it, Windows marks
    /// it as from the internet, and iPhone and iPad say nothing. The core's
    /// own rule, which no platform reads.
    internal PromptLabel? Marking { get; }

    /// Whether a non-null download destination must end in a filename.
    /// True on Windows, where the shell answers with a path from its Save
    /// chooser or a free path in Downloads. The Apple apps keep their
    /// existing path handling. The core's own rule, which no platform reads.
    internal bool RequiresDestinationFilename { get; }

    /// Whether the window that owns a download destination question may
    /// answer it after showing another Space, while the download's Space
    /// remains accessible. True on Windows, where the shell's chooser can
    /// return after a Space change. The core's own rule, which no platform reads.
    internal bool AnswersDestinationsAcrossSpaces { get; }

    /// Whether cancelling a download with a waiting question requires its
    /// owning window. True on Windows, where download rows send choices in
    /// their window's command context. The Apple apps also cancel with a
    /// bare intent. The core's own rule, which no platform reads.
    internal bool RequiresOwningWindowToCancelWhenPrompted { get; }

    /// Whether a Space's Browsing settings offer to ask where each download
    /// is saved, which the platform's download panel then asks: the Mac does
    /// (OhmMac's BrowserSpaceDownloadSettingsModel.swift:33-37). iPhone and
    /// iPad offer no such switch (MobileSpaceDownloadSettingsModel.swift:32
    /// passes none). Windows does: the window hands the destination prompt's
    /// `AsksWhereToSave` to its shell, which asks in the system's Save dialog
    /// (Downloads.svelte.ts). The core's own rule, which no platform reads.
    internal bool AsksWhereToSave { get; }

    /// Whether a Space's Browsing settings show where its downloads land,
    /// with a way to choose another folder and to go back: the Mac does
    /// (OhmMac's BrowserSpaceDownloadSettingsModel.swift:38-42), and iPhone
    /// and iPad do with the Files picker (MobileSpaceDownloadSettingsModel
    /// .swift:31-39), and Windows does with the system's folder dialog
    /// (SpaceDownloadFolder.ts), handing the Space's folder to its shell
    /// for each download (Downloads.svelte.ts). The core's own rule, which no
    /// platform reads.
    internal bool ChoosesSpaceFolder { get; }

    #endregion

    #region Constructors

    /// Sets the rules for one platform.
    internal DownloadRules(
        ByteSizeStyle byteSizeStyle,
        PromptLabel? marking,
        bool requiresDestinationFilename,
        bool answersDestinationsAcrossSpaces,
        bool requiresOwningWindowToCancelWhenPrompted,
        bool asksWhereToSave,
        bool choosesSpaceFolder) {
        ByteSizeStyle = byteSizeStyle;
        Marking = marking;
        RequiresDestinationFilename = requiresDestinationFilename;
        AnswersDestinationsAcrossSpaces = answersDestinationsAcrossSpaces;
        RequiresOwningWindowToCancelWhenPrompted = requiresOwningWindowToCancelWhenPrompted;
        AsksWhereToSave = asksWhereToSave;
        ChoosesSpaceFolder = choosesSpaceFolder;
    }

    #endregion
}
