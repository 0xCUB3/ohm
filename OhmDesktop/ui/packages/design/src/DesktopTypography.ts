import { DesignTypography } from "@ohm/contracts";

/** The Windows faces that give each OhmTypography role its optical size. */
export class DesktopTypography {
    // #region Static Variables

    public static readonly text = '"Segoe UI Variable Text", "Segoe UI", system-ui, sans-serif';
    public static readonly small = '"Segoe UI Variable Small", "Segoe UI", system-ui, sans-serif';
    public static readonly large = '"Segoe UI Variable Display", "Segoe UI", system-ui, sans-serif';
    public static readonly display = `"Ohm Allo", ${DesktopTypography.large}`;

    public static readonly all: readonly DesktopTypography[] = [
        new DesktopTypography(DesignTypography.displayPage, DesktopTypography.display),
        new DesktopTypography(DesignTypography.displaySection, DesktopTypography.display),
        new DesktopTypography(DesignTypography.body, DesktopTypography.text),
        new DesktopTypography(DesignTypography.supportingBody, DesktopTypography.text),
        new DesktopTypography(DesignTypography.controlTitle, DesktopTypography.text),
        new DesktopTypography(DesignTypography.label, DesktopTypography.text),
        new DesktopTypography(DesignTypography.note, DesktopTypography.small),
        new DesktopTypography(DesignTypography.lead, DesktopTypography.large),
        new DesktopTypography(DesignTypography.metadata, DesktopTypography.small),
        new DesktopTypography(DesignTypography.compactMetadata, DesktopTypography.small),
        new DesktopTypography(DesignTypography.badge, DesktopTypography.small),
        new DesktopTypography(DesignTypography.buttonTitle, DesktopTypography.display),
        new DesktopTypography(DesignTypography.compactButtonTitle, DesktopTypography.display),
        new DesktopTypography(DesignTypography.largeButtonTitle, DesktopTypography.display),
        new DesktopTypography(DesignTypography.capsLabel, DesktopTypography.display),
        new DesktopTypography(DesignTypography.sectionHeading, DesktopTypography.display),
        new DesktopTypography(DesignTypography.startPageTitle, DesktopTypography.display),
        new DesktopTypography(DesignTypography.settingsPageTitle, DesktopTypography.display),
        new DesktopTypography(DesignTypography.setupWelcome, DesktopTypography.display),
        new DesktopTypography(DesignTypography.displayFailure, DesktopTypography.display),
    ];

    // #endregion

    // #region Variables

    public readonly role: DesignTypography;
    public readonly family: string;

    // #endregion

    // #region Constructors

    private constructor(role: DesignTypography, family: string) {
        this.role = role;
        this.family = family;
    }

    // #endregion
}
