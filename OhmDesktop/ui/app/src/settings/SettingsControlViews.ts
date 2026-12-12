import {
    type SettingsActionControl,
    type SettingsControl,
    type SettingsControlVisitor,
    type SettingsDestinationControl,
    type SettingsLinkControl,
    type SettingsMenuControl,
    type SettingsNumberControl,
    type SettingsSegmentedControl,
    type SettingsSpaceLinksControl,
    type SettingsSurfaceControl,
    type SettingsSwitchControl,
    visitSettingsControl,
} from "@ohm/contracts";

import SettingsActionRow from "./SettingsActionRow.svelte";
import { SettingsControlView } from "./SettingsControlView";
import SettingsDestinationRow from "./SettingsDestinationRow.svelte";
import SettingsLinkRow from "./SettingsLinkRow.svelte";
import SettingsMenuRow from "./SettingsMenuRow.svelte";
import SettingsNumberRow from "./SettingsNumberRow.svelte";
import type { SettingsPageModel } from "./SettingsPageModel.svelte";
import SettingsSegmentedRow from "./SettingsSegmentedRow.svelte";
import SettingsSpaceLinksRow from "./SettingsSpaceLinksRow.svelte";
import SettingsSurfaceRow from "./SettingsSurfaceRow.svelte";
import SettingsSwitchRow from "./SettingsSwitchRow.svelte";

/**
 * Chooses the component that draws each row of a Settings page through the
 * core's `SettingsControlVisitor`, and hands it its control in its exact
 * type, as each row of the Mac's settings forms is a switch, a menu, a
 * slider, a button, a link, a segmented choice, the window's Spaces or a
 * control drawn by hand:
 * the one place each kind of control meets its component, so a kind the core
 * gains fails to compile until it is drawn.
 */
export class SettingsControlViews implements SettingsControlVisitor<SettingsControlView> {
    // #region Variables

    private readonly page: SettingsPageModel;

    // #endregion

    // #region Constructors

    public constructor(page: SettingsPageModel) {
        this.page = page;
    }

    // #endregion

    // #region Actions - Rows

    /** The component that draws a row whose control is `control`, with its props. */
    public of(control: SettingsControl): SettingsControlView {
        return visitSettingsControl(control, this);
    }

    public settingsSwitchControl(control: SettingsSwitchControl): SettingsControlView {
        return SettingsControlView.row(SettingsSwitchRow, { control, page: this.page });
    }

    public settingsMenuControl(control: SettingsMenuControl): SettingsControlView {
        return SettingsControlView.row(SettingsMenuRow, { control, page: this.page });
    }

    public settingsNumberControl(control: SettingsNumberControl): SettingsControlView {
        return SettingsControlView.row(SettingsNumberRow, { control, page: this.page });
    }

    public settingsActionControl(control: SettingsActionControl): SettingsControlView {
        return SettingsControlView.row(SettingsActionRow, { control, page: this.page });
    }

    public settingsSurfaceControl(control: SettingsSurfaceControl): SettingsControlView {
        const surface = this.page.surfaces.of(control.surface);
        return surface.isFramed
            ? SettingsControlView.row(SettingsSurfaceRow, { control, page: this.page }, surface.footnote)
            : SettingsControlView.unframed(SettingsSurfaceRow, { control, page: this.page }, surface.footnote);
    }

    public settingsDestinationControl(control: SettingsDestinationControl): SettingsControlView {
        return SettingsControlView.row(SettingsDestinationRow, { control, page: this.page });
    }

    public settingsLinkControl(control: SettingsLinkControl): SettingsControlView {
        return SettingsControlView.row(SettingsLinkRow, { control, page: this.page });
    }

    public settingsSegmentedControl(control: SettingsSegmentedControl): SettingsControlView {
        return SettingsControlView.row(SettingsSegmentedRow, { control, page: this.page });
    }

    public settingsSpaceLinksControl(control: SettingsSpaceLinksControl): SettingsControlView {
        return SettingsControlView.row(SettingsSpaceLinksRow, { control, page: this.page });
    }

    // #endregion
}
