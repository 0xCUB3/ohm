import { type BrandColor, FolderStateStatics, Tincture } from "@ohm/contracts";

// #region Types

/** The color and actions of the item this picker edits. */
export interface ColorPickerProps {
    readonly title: string;
    readonly color: BrandColor;
    readonly resetTitle: string | null;
    onChoose(color: BrandColor): void;
    onReset(): void;
}

interface ColorChoice {
    readonly title: string;
    readonly color: BrandColor;
}

// #endregion

/** Edits a folder or split's color with the Mac's BrowserFolderColorPicker swatches and a native color well. */
export class ColorPickerModel {
    // #region Static Variables

    /** The folder's standard color followed by the core's house tinctures. */
    public static readonly choices: readonly ColorChoice[] = [
        { title: Tincture.winterSlate.title, color: FolderStateStatics.defaultColor },
        ...[
            Tincture.ink,
            Tincture.indigo,
            Tincture.ocean,
            Tincture.sky,
            Tincture.teal,
            Tincture.sage,
            Tincture.gold,
            Tincture.ember,
            Tincture.rose,
            Tincture.sand,
        ].map((tincture) => ({ title: tincture.title, color: tincture.color })),
    ];

    // #endregion

    // #region Variables

    private readonly item: ColorPickerProps;

    /** The current color in the format accepted by the system color input. */
    public get hex(): string {
        const { red, green, blue } = this.item.color;
        return `#${this.hexByte(red)}${this.hexByte(green)}${this.hexByte(blue)}`;
    }

    // #endregion

    // #region Constructors

    /** Edits the color of the item that opened the picker. */
    public constructor(item: ColorPickerProps) {
        this.item = item;
    }

    // #endregion

    // #region Actions - Choosing

    /** Whether this swatch matches the item's color to the precision of the color well. */
    public isChosen(choice: BrandColor): boolean {
        const { red, green, blue } = this.item.color;
        return (
            Math.abs(red - choice.red) < 0.004 &&
            Math.abs(green - choice.green) < 0.004 &&
            Math.abs(blue - choice.blue) < 0.004
        );
    }

    /** Applies the swatch to the item. */
    public choose(color: BrandColor): void {
        this.item.onChoose(color);
    }

    /** Applies the color read from the native color input. */
    public chooseHex(hex: string): void {
        const value = Number.parseInt(hex.slice(1), 16);
        this.choose({
            red: ((value >> 16) & 255) / 255,
            green: ((value >> 8) & 255) / 255,
            blue: (value & 255) / 255,
            alpha: 1,
        });
    }

    /** Restores the item's standard color. */
    public reset(): void {
        this.item.onReset();
    }

    private hexByte(part: number): string {
        return Math.round(part * 255)
            .toString(16)
            .padStart(2, "0");
    }

    // #endregion
}
