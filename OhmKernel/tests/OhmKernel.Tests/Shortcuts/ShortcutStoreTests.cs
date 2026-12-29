using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

/// Shortcut choices are device state: the device store keeps them beside the
/// session, and a change that would take another command's keys waits for the
/// person to confirm it.
public sealed partial class BrowserContractsTests {
    private static Dictionary<ShortcutCommand, ShortcutBinding> Bindings(IReadOnlyList<Change> changes) =>
        Assert.Single(changes.OfType<ShortcutsChanged>()).Bindings.ToDictionary(binding => binding.Command);

    private static Dictionary<ShortcutCommand, ShortcutBinding> Bindings(ShortcutBindings current) =>
        current.Bindings.ToDictionary(binding => binding.Command);

    private static KeyCombination Typed(string character, ShortcutModifiers modifiers) => new(character, false, modifiers);

    /// Earlier releases saved a Shift chord on a digit key by the symbol Shift
    /// types there, ⌘⇧@ for ⇧⌘2 on a US layout, while the catalog names the
    /// digit. Those chords name the digit once, unless another command holds
    /// it, and a later adoption on any layout changes nothing. Each command's
    /// chosen preference stays with it.
    [Fact]
    public void ShortcutsSavedWithAShiftedDigitSymbolNameTheDigitOnce() {
        using var directory = new StorageDirectory();
        var shift = ShortcutModifiers.Command | ShortcutModifiers.Shift;
        {
            var (app, _, _) = DeviceApp(directory);
            using var disposal = app;
            app.Send(new AssignShortcut(ShortcutCommand.ShowHistory, Typed("@", shift)));
            app.Send(new AssignShortcut(ShortcutCommand.ShowArchive, Typed("$", shift)));
            app.Send(new AssignShortcut(ShortcutCommand.ClearSiteCookies, Typed("4", shift)));
            app.Send(new ChooseShortcutPreference(ShortcutCommand.ShowHistory, ShortcutPreference.PreferWebsite));
            var renamed = Bindings(app.Send(new AdoptShiftedDigitShortcuts([new("@", "2"), new("$", "4")])));
            Assert.Equal(Typed("2", shift), renamed[ShortcutCommand.ShowHistory].Keys);
            Assert.Equal(ShortcutPreference.PreferWebsite, renamed[ShortcutCommand.ShowHistory].Preference);
            Assert.Equal(Typed("$", shift), renamed[ShortcutCommand.ShowArchive].Keys);
            Assert.Equal(Typed("4", shift), renamed[ShortcutCommand.ClearSiteCookies].Keys);

            app.Send(new UnassignShortcut(ShortcutCommand.ClearSiteCookies));
            var again = Bindings(app.Send(new AdoptShiftedDigitShortcuts([new("$", "4")])));
            Assert.Equal(Typed("$", shift), again[ShortcutCommand.ShowArchive].Keys);
        }

        var (relaunched, _, _) = DeviceApp(directory);
        using var relaunchedDisposal = relaunched;
        var restored = Bindings(relaunched.Send(new AdoptShiftedDigitShortcuts([new("$", "4")])));
        Assert.Equal(Typed("2", shift), restored[ShortcutCommand.ShowHistory].Keys);
        Assert.Equal(ShortcutPreference.PreferWebsite, restored[ShortcutCommand.ShowHistory].Preference);
        Assert.Equal(Typed("$", shift), restored[ShortcutCommand.ShowArchive].Keys);
    }

    [Fact]
    public void KeysAnotherCommandHoldsWaitForConfirmationAndEveryChangeSurvivesARelaunch() {
        using var directory = new StorageDirectory();
        var find = Typed("f", ShortcutModifiers.Command);
        var chord = Typed("u", ShortcutModifiers.Command | ShortcutModifiers.Shift);
        {
            var (app, _, _) = DeviceApp(directory);
            using var disposal = app;
            // Taking a default's keys is refused, naming the command that holds them.
            Assert.Equal([ShortcutCommand.FindInPage], Assert.IsType<ShortcutInUse>(Assert.Throws<Rejected>(() =>
                app.Send(new AssignShortcut(ShortcutCommand.NewTab, find))).Rejection).Commands);
            Assert.Equal(new InvalidShortcut(Typed("t", ShortcutModifiers.None)), Assert.Throws<Rejected>(() =>
                app.Send(new AssignShortcut(ShortcutCommand.NewTab, Typed("t", ShortcutModifiers.None)))).Rejection);
            // A function key types nothing, so it makes a shortcut on its own; another special key does not.
            var f12 = new KeyCombination("f12", true, ShortcutModifiers.None);
            Assert.Equal(f12, Bindings(app.Send(new AssignShortcut(ShortcutCommand.ShowWebInspector, f12)))[ShortcutCommand.ShowWebInspector].Keys);
            Assert.Equal(new InvalidShortcut(new KeyCombination("escape", true, ShortcutModifiers.None)), Assert.Throws<Rejected>(() =>
                app.Send(new AssignShortcut(ShortcutCommand.NewTab, new KeyCombination("escape", true, ShortcutModifiers.None)))).Rejection);
            Assert.Equal(new InvalidShortcut(new KeyCombination("hyper", true, ShortcutModifiers.Command)), Assert.Throws<Rejected>(() =>
                app.Send(new ReassignShortcut(ShortcutCommand.NewTab, new KeyCombination("hyper", true, ShortcutModifiers.Command))))
                .Rejection);

            var assigned = Bindings(app.Send(new AssignShortcut(ShortcutCommand.NewTab, chord)));
            Assert.Equal(chord, assigned[ShortcutCommand.NewTab].Keys);
            Assert.Empty(app.Send(new AssignShortcut(ShortcutCommand.NewTab, chord)).OfType<ShortcutsChanged>());
            Assert.Equal([ShortcutCommand.NewTab], Assert.IsType<ShortcutInUse>(Assert.Throws<Rejected>(() =>
                app.Send(new AssignShortcut(ShortcutCommand.NewWindow, chord))).Rejection).Commands);

            // Confirming takes the keys from their holder, which is left without any.
            var reassigned = Bindings(app.Send(new ReassignShortcut(ShortcutCommand.NewWindow, chord)));
            Assert.Equal(chord, reassigned[ShortcutCommand.NewWindow].Keys);
            Assert.Null(reassigned[ShortcutCommand.NewTab].Keys);
            Assert.True(reassigned[ShortcutCommand.NewTab].IsCustomized);

            // Resetting one command restores its default and nothing else.
            var reset = Bindings(app.Send(new ResetShortcut(ShortcutCommand.NewTab)));
            Assert.Equal(Typed("t", ShortcutModifiers.Command), reset[ShortcutCommand.NewTab].Keys);
            Assert.Equal(chord, reset[ShortcutCommand.NewWindow].Keys);
            Assert.Null(Bindings(app.Send(new UnassignShortcut(ShortcutCommand.ShowHistory)))[ShortcutCommand.ShowHistory].Keys);

            // A preference is a choice of its own; a command reserved from pages keeps Ohm's.
            Assert.Equal(ShortcutPreference.UseBoth, reset[ShortcutCommand.ToggleSidebar].Preference);
            var preferred = Bindings(app.Send(new ChooseShortcutPreference(ShortcutCommand.ToggleSidebar, ShortcutPreference.PreferWebsite)));
            Assert.Equal(ShortcutPreference.PreferWebsite, preferred[ShortcutCommand.ToggleSidebar].Preference);
            Assert.True(preferred[ShortcutCommand.ToggleSidebar].IsCustomized);
            Assert.Empty(app.Send(new ChooseShortcutPreference(ShortcutCommand.NewTab, ShortcutPreference.PreferWebsite))
                .OfType<ShortcutsChanged>());
            Assert.False(preferred[ShortcutCommand.NewTab].ChoosesPreference);

            // Keys a text field edits with stay the field's first, whatever the command prefers.
            var undo = Bindings(app.Send(new AssignShortcut(ShortcutCommand.ReopenClosedTab, Typed("z", ShortcutModifiers.Command))));
            Assert.Equal(ShortcutPreference.PreferWebsite, undo[ShortcutCommand.ReopenClosedTab].Preference);
            Assert.False(undo[ShortcutCommand.ReopenClosedTab].ChoosesPreference);
            Assert.True(undo[ShortcutCommand.ReopenClosedTab].YieldsToTextEditing);
        }

        var (relaunched, _, _) = DeviceApp(directory);
        using var relaunchedDisposal = relaunched;
        var current = relaunched.Query(new GetShortcuts());
        Assert.True(current.IsCustomized);
        var restored = Bindings(current);
        Assert.Equal(chord, restored[ShortcutCommand.NewWindow].Keys);
        Assert.Null(restored[ShortcutCommand.ShowHistory].Keys);
        Assert.Equal(Typed("t", ShortcutModifiers.Command), restored[ShortcutCommand.NewTab].Keys);
        Assert.Equal(ShortcutPreference.PreferWebsite, restored[ShortcutCommand.ToggleSidebar].Preference);
        Assert.Equal(ShortcutPreference.UseBoth,
            Bindings(relaunched.Send(new ResetShortcut(ShortcutCommand.ToggleSidebar)))[ShortcutCommand.ToggleSidebar].Preference);

        // Resetting every shortcut forgets them all, on disk too.
        var cleared = Assert.Single(relaunched.Send(new ResetShortcuts()).OfType<ShortcutsChanged>());
        Assert.False(cleared.IsCustomized);
        Assert.All(cleared.Bindings, binding => Assert.False(binding.IsCustomized));
        Assert.Empty(relaunched.Send(new ResetShortcuts()).OfType<ShortcutsChanged>());
    }
}
