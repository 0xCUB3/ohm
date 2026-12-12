import qrcode from "qrcode-generator";

/**
 * An address drawn as a QR code another device's camera reads, as the Mac's
 * `SiteControlsQRCodePage` draws one: the address's UTF-8 bytes at error
 * correction level M, one unit a module, for the view to scale.
 */
export class PageQrCode {
    // #region Static Variables

    private static readonly encoder = new TextEncoder();

    /** The most bytes a QR code holds at level M. */
    private static readonly capacity = 2331;

    // #endregion

    // #region Variables

    /** How many modules the code has on a side. */
    public readonly size: number;

    /** The dark modules as one SVG path, in module units. */
    public readonly path: string;

    // #endregion

    // #region Constructors

    private constructor(size: number, path: string) {
        this.size = size;
        this.path = path;
    }

    // #endregion

    // #region Actions - Drawing

    /** `text` drawn as a QR code, or null when it is too long for one. */
    public static of(text: string): PageQrCode | null {
        const bytes = PageQrCode.encoder.encode(text);
        if (bytes.length > PageQrCode.capacity) return null;
        const code = qrcode(0, "M");
        // The library writes each character's low byte, so the UTF-8 bytes go
        // one to a character, as the Mac encodes `Data(text.utf8)`.
        code.addData(String.fromCharCode(...bytes), "Byte");
        try {
            code.make();
        } catch {
            return null;
        }
        const size = code.getModuleCount();
        const modules: string[] = [];
        for (let row = 0; row < size; row++) {
            for (let column = 0; column < size; column++) {
                if (code.isDark(row, column)) modules.push(`M${column} ${row}h1v1h-1z`);
            }
        }
        return new PageQrCode(size, modules.join(""));
    }

    // #endregion
}
