import { BannerPatternEdit, EditedLook, LookPaint, type SpaceBannerPattern } from "@ohm/contracts";

import { CoreAnswer } from "../../core/CoreAnswer.svelte";
import type { CoreConnection } from "../../Session";
import type { PaintedLook, SpaceAppearanceModel } from "./SpaceAppearanceModel.svelte";

/**
 * A sidebar pattern's tile, as the Mac's forge draws it: the look the
 * galleries draw from wearing the pattern, as the core makes it
 * (`EditedLook` of a `BannerPatternEdit`), in the paint the core works out
 * for that look (`LookPaint`). Choosing it draws the pattern on the Space.
 * Construct it while a component initializes.
 */
export class PatternTile {
    // #region Variables

    public readonly pattern: SpaceBannerPattern;
    private readonly editor: SpaceAppearanceModel;
    private readonly edited: CoreAnswer<EditedLook>;
    private readonly painted: CoreAnswer<LookPaint>;

    /** The look wearing the pattern and its paint, or null before the core has worked both out. */
    public get drawing(): PaintedLook | null {
        const look = this.edited.current;
        const paint = this.painted.current;
        return look && paint ? { look, paint } : null;
    }

    /** Whether the Space's sidebar wears the pattern, as the core says (`LookChoices`' worn pattern). */
    public get isWorn(): boolean {
        return this.editor.choices?.wornPattern === this.pattern;
    }

    // #endregion

    // #region Constructors

    public constructor(connection: CoreConnection, editor: SpaceAppearanceModel, pattern: SpaceBannerPattern) {
        this.editor = editor;
        this.pattern = pattern;
        this.edited = new CoreAnswer(connection, () =>
            EditedLook({ look: editor.preview.look, lookEdit: BannerPatternEdit({ pattern }) }),
        );
        this.painted = new CoreAnswer(connection, () => {
            const look = this.edited.current;
            return look ? LookPaint({ look }) : null;
        });
    }

    // #endregion

    // #region Actions - Choosing

    /** Draws the pattern on the Space's sidebar. */
    public choose(): void {
        this.editor.choosePattern(this.pattern);
    }

    // #endregion
}
