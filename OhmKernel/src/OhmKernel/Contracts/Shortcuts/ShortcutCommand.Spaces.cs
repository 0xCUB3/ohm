using static OhmKernel.Contracts.ShortcutModifiers;

namespace OhmKernel.Contracts;

public sealed partial class ShortcutCommand {
    #region Static Variables

    public static readonly ShortcutCommand PreviousSpace = new(Kinds.PreviousSpace, name: "previousSpace",
        ShortcutSection.Spaces, title: "Previous Space", symbol: "chevron.up",
        shortcuts: Everywhere(Special(ShortcutSpecialKey.LeftArrow, Command | Option)),
        searchTerms: "switch cycle spaces left right arrow", whenPageUsesKeys: ShortcutPreference.PreferOhm,
        spaceDirection: AdjacentDirection.Previous,
        perform: run => {
            if (run.WindowId is { } windowId) run.CommitWindow(new ShowAdjacentSpace(windowId, AdjacentDirection.Previous));
        });

    public static readonly ShortcutCommand NextSpace = new(Kinds.NextSpace, name: "nextSpace", ShortcutSection.Spaces,
        title: "Next Space", symbol: "chevron.down",
        shortcuts: Everywhere(Special(ShortcutSpecialKey.RightArrow, Command | Option)),
        searchTerms: "switch cycle spaces left right arrow", whenPageUsesKeys: ShortcutPreference.PreferOhm,
        spaceDirection: AdjacentDirection.Next,
        perform: run => {
            if (run.WindowId is { } windowId) run.CommitWindow(new ShowAdjacentSpace(windowId, AdjacentDirection.Next));
        });

    public static readonly ShortcutCommand SelectSpace1 = SelectingSpace(name: "selectSpace1", number: 1);
    public static readonly ShortcutCommand SelectSpace2 = SelectingSpace(name: "selectSpace2", number: 2);
    public static readonly ShortcutCommand SelectSpace3 = SelectingSpace(name: "selectSpace3", number: 3);
    public static readonly ShortcutCommand SelectSpace4 = SelectingSpace(name: "selectSpace4", number: 4);
    public static readonly ShortcutCommand SelectSpace5 = SelectingSpace(name: "selectSpace5", number: 5);
    public static readonly ShortcutCommand SelectSpace6 = SelectingSpace(name: "selectSpace6", number: 6);
    public static readonly ShortcutCommand SelectSpace7 = SelectingSpace(name: "selectSpace7", number: 7);
    public static readonly ShortcutCommand SelectSpace8 = SelectingSpace(name: "selectSpace8", number: 8);
    public static readonly ShortcutCommand SelectSpace9 = SelectingSpace(name: "selectSpace9", number: 9);

    #endregion

    #region Actions - Spaces

    /// ⌃1–⌃9 select the Nth Space; on Windows, whose Windows key and a number
    /// opens a taskbar app, Alt+1–Alt+9.
    private static ShortcutCommand SelectingSpace(string name, int number) => new(Kinds.SelectNumbered, name,
        ShortcutSection.Spaces, title: "Select Space %lld", symbol: "rectangle.3.group",
        perform: run => NumberedSelectionTarget.Space.Select(run, number),
        shortcuts: ElseOnWindows(Character(Digit(number), Control), Character(Digit(number), Option)),
        selects: NumberedSelectionTarget.Space, number: number,
        offersInPalette: false, whenPageUsesKeys: ShortcutPreference.PreferOhm);

    #endregion
}
