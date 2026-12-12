/** Copy URL visibility follows the Mac's BrowserSidebarAddressFieldMetrics. */
export class AddressFieldCopy {
    // #region Static Variables

    private static readonly minimumWidth = 200;
    private static readonly touchPointer = "touch";

    // #endregion

    // #region Variables

    private hovering = $state(false);
    private focused = $state(false);
    public width = $state(0);
    public readonly revealed = $derived(this.width >= AddressFieldCopy.minimumWidth || this.hovering || this.focused);

    // #endregion

    // #region Actions - Input

    public pointerEntered(event: PointerEvent): void {
        this.hovering = event.pointerType !== AddressFieldCopy.touchPointer;
    }

    public pointerLeft(): void {
        this.hovering = false;
    }

    public focusEntered(): void {
        this.focused = true;
    }

    public focusLeft(event: FocusEvent): void {
        this.focused =
            event.currentTarget instanceof Node &&
            event.relatedTarget instanceof Node &&
            event.currentTarget.contains(event.relatedTarget);
    }

    // #endregion
}
