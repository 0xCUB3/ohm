import { SpecialKey } from "../../core/SpecialKey";
import type { MenuLayer } from "./MenuLayer.svelte";
import type { MenuPanel } from "./MenuPanel.svelte";

/**
 * A key an open menu answers, as Windows' menus do, and what it does to the
 * innermost panel: the arrows move through the rows and into and out of
 * submenus, Home and End go to the first and last row, Enter and Space
 * choose, Escape closes the innermost panel and Tab the whole menu. A letter
 * is no member: it goes to the next row it starts.
 */
export class MenuKey {
    // #region Static Variables

    public static readonly down = new MenuKey(SpecialKey.downArrow, (_layer, panel) =>
        panel.highlight(panel.following()),
    );

    public static readonly up = new MenuKey(SpecialKey.upArrow, (_layer, panel) => panel.highlight(panel.preceding()));

    public static readonly home = new MenuKey(SpecialKey.home, (_layer, panel) => panel.highlight(panel.first()));

    public static readonly end = new MenuKey(SpecialKey.end, (_layer, panel) => panel.highlight(panel.last()));

    public static readonly right = new MenuKey(SpecialKey.rightArrow, (_layer, panel) =>
        panel.lines[panel.highlighted]?.enter(panel, panel.highlighted),
    );

    public static readonly left = new MenuKey(SpecialKey.leftArrow, (layer, panel) => layer.stepOut(panel));

    public static readonly escape = new MenuKey(SpecialKey.escape, (layer, panel) => layer.dismiss(panel));

    public static readonly tab = new MenuKey(SpecialKey.tab, (layer) => layer.finish(null));

    public static readonly enter = new MenuKey(SpecialKey.returnKey, (layer, panel) =>
        layer.choose(panel, panel.highlighted),
    );

    public static readonly space = new MenuKey(SpecialKey.space, (layer, panel) =>
        layer.choose(panel, panel.highlighted),
    );

    public static readonly all: readonly MenuKey[] = [
        MenuKey.down,
        MenuKey.up,
        MenuKey.home,
        MenuKey.end,
        MenuKey.right,
        MenuKey.left,
        MenuKey.escape,
        MenuKey.tab,
        MenuKey.enter,
        MenuKey.space,
    ];

    // #endregion

    // #region Variables

    /** The key, whose spelling the DOM reports. */
    private readonly key: SpecialKey;

    private readonly act: (layer: MenuLayer, panel: MenuPanel) => void;

    // #endregion

    // #region Constructors

    private constructor(key: SpecialKey, act: (layer: MenuLayer, panel: MenuPanel) => void) {
        this.key = key;
        this.act = act;
    }

    // #endregion

    // #region Actions - Keys

    /** The menu's key `event` presses, or none for one it does not answer. */
    public static pressedBy(event: KeyboardEvent): MenuKey | undefined {
        return MenuKey.all.find((candidate) => candidate.key.matches(event));
    }

    /** Does what the key does to `panel`, the innermost panel of `layer`'s menu. */
    public perform(layer: MenuLayer, panel: MenuPanel): void {
        this.act(layer, panel);
    }

    // #endregion
}
