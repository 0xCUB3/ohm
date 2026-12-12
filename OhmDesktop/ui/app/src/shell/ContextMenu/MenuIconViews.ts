import {
    type MenuIcon,
    type MenuIconVisitor,
    type SpaceOhmMenuIcon,
    type SymbolMenuIcon,
    type TintedSymbolMenuIcon,
    visitMenuIcon,
} from "@ohm/contracts";

import { MenuView } from "./MenuView";
import SpaceOhmMenuIconView from "./SpaceOhmMenuIconView.svelte";
import SymbolMenuIconView from "./SymbolMenuIconView.svelte";
import TintedSymbolMenuIconView from "./TintedSymbolMenuIconView.svelte";

/**
 * Chooses the component that draws a menu row's icon through the core's
 * `MenuIconVisitor`, as every row of the Mac's menus shows one: an SF Symbol
 * for an action, one in a folder's colour, or a Space's ohm.
 */
export class MenuIconViews implements MenuIconVisitor<MenuView> {
    // #region Static Variables

    /** The icons' views, which keep nothing of their own. */
    public static readonly shared = new MenuIconViews();

    // #endregion

    // #region Actions - Icons

    /** The component that draws `icon`, with its props. */
    public of(icon: MenuIcon): MenuView {
        return visitMenuIcon(icon, this);
    }

    public symbolMenuIcon(icon: SymbolMenuIcon): MenuView {
        return MenuView.of(SymbolMenuIconView, { icon });
    }

    public tintedSymbolMenuIcon(icon: TintedSymbolMenuIcon): MenuView {
        return MenuView.of(TintedSymbolMenuIconView, { icon });
    }

    public spaceOhmMenuIcon(icon: SpaceOhmMenuIcon): MenuView {
        return MenuView.of(SpaceOhmMenuIconView, { icon });
    }

    // #endregion
}
