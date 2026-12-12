using System.Globalization;
using System.Text.RegularExpressions;

using OhmKernel.Application;
using OhmKernel.Contracts;
using OhmKernel.Generator;

using Xunit;

namespace OhmKernel.Tests;

/// Each Space confirmation and lock-removal platform action carries the Mac's
/// exact words and the concrete intent that applies the change unchanged, and
/// asks nothing when the Space it names has gone meanwhile.
public sealed partial class BrowserContractsTests {
    #region Static Variables

    private static readonly StringCatalog SpaceQuestionCatalog = LoadSpaceQuestionCatalog();

    #endregion

    #region Actions - Space questions

    /// Deleting a Space alone, a Sub-Space, a primary handing its group over,
    /// and a primary with one or several Sub-Spaces each carry the Mac's exact
    /// words (including the String Catalog plural) and send the intent that
    /// applies the change.
    [Fact]
    public void DeletingSpacesCarriesTheMacsWordsAndIntents() {
        var (work, clientA, clientB, personal) = (Fixed(4_100), Fixed(4_101), Fixed(4_102), Fixed(4_103));
        var (workProfile, clientAProfile, clientBProfile, personalProfile) = (Fixed(4_110), Fixed(4_111), Fixed(4_112), Fixed(4_113));
        var (workPin, clientATab, clientBTab, personalTab) = (Fixed(4_120), Fixed(4_121), Fixed(4_122), Fixed(4_123));

        TestDevice MakeDevice() => new(SessionOf(
            SpaceOf(work, workProfile, "Work", tabs: [TabOf(workPin, placement: "pinned")]),
            Joined(SpaceOf(clientA, clientAProfile, "Client A", tabs: [TabOf(clientATab)]), work, workProfile, at: 100),
            Joined(SpaceOf(clientB, clientBProfile, "Client B", tabs: [TabOf(clientBTab)]), work, workProfile, at: 100),
            SpaceOf(personal, personalProfile, "Personal", tabs: [TabOf(personalTab)])));

        // Standalone Space: deletes Space and its data.
        using (var device = MakeDevice()) {
            var window = device.Open(personal, (personal, personalTab));
            var action = Assert.IsType<ConfirmDeleteSpace>(
                ChooseSpaceAction(device, window, personal, SpaceMenuAction.Delete));
            Assert.Equal("Delete “Personal”?", ReadSpaceText(action.Question.Title));
            Assert.Equal(
                "This permanently removes this Space’s browser data from Ohm. Downloaded files you already saved are kept.",
                ReadSpaceText(action.Question.Message));
            Assert.Equal("Delete Space and Data", ReadSpaceText(action.Question.ConfirmTitle));
            Assert.True(action.Question.IsDestructive);
            Assert.Empty(action.UnlockingSpaceIds);
            Assert.Empty(action.Successors);

            device.Send(action.Question.Intent);
            var deletion = device.Authority.Current.PendingDeletion(personal)!;
            Assert.Equal([personalProfile], deletion.Erasing);
            Assert.Equal([work, clientA, clientB], device.Authority.Current.StayingSpaces.Select(space => space.Id));
            Assert.Equal(work, device.Space(window));
        }

        // Sub-Space: deletes its tabs, leaves primary's profile untouched, erases its own unused profile.
        using (var device = MakeDevice()) {
            var window = device.Open(clientB, (clientB, clientBTab));
            var action = Assert.IsType<ConfirmDeleteSpace>(
                ChooseSpaceAction(device, window, clientB, SpaceMenuAction.Delete));
            Assert.Equal("Delete “Client B”?", ReadSpaceText(action.Question.Title));
            Assert.Equal(
                "Deletes its tabs. Work’s sign-ins, history, passwords and extensions stay.",
                ReadSpaceText(action.Question.Message));
            Assert.Equal("Delete Sub-Space", ReadSpaceText(action.Question.ConfirmTitle));
            Assert.True(action.Question.IsDestructive);
            Assert.Empty(action.UnlockingSpaceIds);
            Assert.Empty(action.Successors);

            device.Send(action.Question.Intent);
            var deletion = device.Authority.Current.PendingDeletion(clientB)!;
            Assert.Equal([clientBProfile], deletion.Erasing);
            Assert.Equal([work, clientA, personal], device.Authority.Current.StayingSpaces.Select(space => space.Id));

            // With one Sub-Space left, deleting the primary and its Sub-Space uses the singular catalog form.
            var oneSubSpace = Assert.IsType<ConfirmDeleteSpaceWithSubSpaces>(
                ChooseSpaceAction(device, window, work, SpaceMenuAction.DeleteWithSubSpaces));
            Assert.Equal("Delete “Work” and its Sub-Space?", ReadSpaceText(oneSubSpace.Question.Title));
        }

        // Primary with several Sub-Spaces deleted together: uses the plural catalog form and deletes the whole group.
        using (var device = MakeDevice()) {
            var window = device.Open(work, (work, workPin));
            var action = Assert.IsType<ConfirmDeleteSpaceWithSubSpaces>(
                ChooseSpaceAction(device, window, work, SpaceMenuAction.DeleteWithSubSpaces));
            Assert.Equal("Delete “Work” and its 2 Sub-Spaces?", ReadSpaceText(action.Question.Title));
            Assert.Equal(
                "This permanently removes their tabs and browser data from Ohm. Downloaded files you already saved are kept.",
                ReadSpaceText(action.Question.Message));
            Assert.Equal("Delete Spaces and Data", ReadSpaceText(action.Question.ConfirmTitle));
            Assert.True(action.Question.IsDestructive);

            device.Send(action.Question.Intent);
            var session = device.Authority.Current;
            Assert.Equal([personal], session.StayingSpaces.Select(space => space.Id));
            Assert.Equal([clientA, clientB, work], session.SpaceDeletions.Select(deletion => deletion.SpaceId));
            Assert.Equal([clientAProfile], session.PendingDeletion(clientA)!.Erasing);
            Assert.Equal([clientBProfile], session.PendingDeletion(clientB)!.Erasing);
            Assert.Equal([workProfile], session.PendingDeletion(work)!.Erasing);
            Assert.Equal(personal, device.Space(window));
        }

        // Primary deleted alone: names successors, unlocks the primary, and hands the group and pins to the chosen one.
        using (var device = MakeDevice()) {
            var window = device.Open(work, (work, workPin));
            var action = Assert.IsType<ConfirmDeleteSpace>(
                ChooseSpaceAction(device, window, work, SpaceMenuAction.Delete));
            Assert.Equal("Delete “Work”?", ReadSpaceText(action.Question.Title));
            Assert.Equal(
                "Choose the Space that keeps Work’s sign-ins, history, passwords and pinned tabs.",
                ReadSpaceText(action.Question.Message));
            Assert.Equal("Delete Work", ReadSpaceText(action.Question.ConfirmTitle));
            Assert.True(action.Question.IsDestructive);
            Assert.Equal([work], action.UnlockingSpaceIds);
            Assert.Equal([clientA, clientB], action.Successors.Select(successor => successor.SpaceId));
            Assert.Equal(["Client A", "Client B"], action.Successors.Select(successor => successor.Name));

            device.Send(action.Successors[1].Intent);
            var session = device.Authority.Current;
            Assert.Equal([clientB, clientA, personal], session.StayingSpaces.Select(space => space.Id));
            Assert.Equal(clientB, session.PendingDeletion(work)!.SuccessorId);
            Assert.Empty(session.PendingDeletion(work)!.Erasing);
            Assert.Equal(workProfile, session.Space(clientB)!.ProfileId);
            Assert.Equal(clientB, session.Space(clientA)!.PrimaryId);
            Assert.Contains(session.Space(clientB)!.Tabs, tab => tab.Id == workPin && tab.IsPinned);
            Assert.DoesNotContain(session.Space(work)!.Tabs, tab => tab.IsPinned);
            Assert.Equal(clientB, device.Space(window));
        }
    }

    /// Joining a Space to another's group and separating a Sub-Space carry the
    /// Mac's exact words, unlocking Spaces and intents, and confirming applies
    /// each change cleanly.
    [Fact]
    public void JoiningAndSeparatingCarriesTheMacsWordsAndIntents() {
        var (work, personal) = (Fixed(4_200), Fixed(4_201));
        var (workProfile, personalProfile) = (Fixed(4_210), Fixed(4_211));
        var (workTab, personalTab) = (Fixed(4_220), Fixed(4_221));
        using var device = new TestDevice(SessionOf(
            SpaceOf(work, workProfile, "Work", tabs: [TabOf(workTab)]),
            SpaceOf(personal, personalProfile, "Personal", tabs: [TabOf(personalTab)])));
        var window = device.Open(personal, (personal, personalTab));
        var context = new CommandContext(window, PageId: null, InterfaceLayoutDirection.LeftToRight);

        var join = Assert.IsType<ConfirmJoinSpaceGroup>(Assert.IsType<PlatformActionRequested>(
            Assert.Single(device.Send(new ChooseMenuEntry(new JoinSpaceGroupChoice(device.Workspace, personal, work), context)))).Action);
        Assert.Equal("Make “Personal” a Sub-Space of “Work”?", ReadSpaceText(join.Question.Title));
        Assert.Equal(
            "Personal will use Work’s sign-ins, history and extensions. Its own sign-ins and website data stay on this device and come back if you separate it.",
            ReadSpaceText(join.Question.Message));
        Assert.Equal("Make Sub-Space", ReadSpaceText(join.Question.ConfirmTitle));
        Assert.False(join.Question.IsDestructive);
        Assert.Equal([personal, work], join.UnlockingSpaceIds);
        Assert.Equal("Update Ohm on your other devices to share sign-ins there.", ReadSpaceText(join.UpdateNotice));

        device.Send(join.Question.Intent);
        var joined = device.Authority.Current.Space(personal)!;
        Assert.Equal(work, joined.PrimaryId);
        Assert.Equal(workProfile, joined.ProfileId);
        Assert.Contains(joined.Tabs, tab => tab.Id == personalTab);

        var separate = Assert.IsType<ConfirmSeparateSpace>(
            ChooseSpaceAction(device, window, personal, SpaceMenuAction.SeparateFromPrimary));
        Assert.Equal("Separate “Personal” from “Work”?", ReadSpaceText(separate.Question.Title));
        Assert.Equal(
            "Personal will use sign-ins and extensions of its own. It keeps its tabs.",
            ReadSpaceText(separate.Question.Message));
        Assert.Equal("Separate", ReadSpaceText(separate.Question.ConfirmTitle));
        Assert.False(separate.Question.IsDestructive);
        Assert.Equal([personal], separate.UnlockingSpaceIds);

        device.Send(separate.Question.Intent);
        var separated = device.Authority.Current.Space(personal)!;
        Assert.Null(separated.PrimaryId);
        Assert.Equal(personalProfile, separated.ProfileId);
        Assert.Contains(separated.Tabs, tab => tab.Id == personalTab);
    }

    /// Removing a Space's lock carries the Mac's exact unlock reason and error
    /// copy together with the intent that opens the Space once authenticated.
    [Fact]
    public void RemovingASpaceLockCarriesTheMacsWordsAndIntent() {
        var (work, personal) = (Fixed(4_300), Fixed(4_301));
        using var device = new TestDevice(SessionOf(
            Locked(SpaceOf(work, Fixed(4_310), "Work", tabs: [TabOf(Fixed(4_320))])),
            SpaceOf(personal, Fixed(4_311), "Personal", tabs: [TabOf(Fixed(4_321))])));
        var window = device.Open(personal, (personal, Fixed(4_321)));

        var removal = Assert.IsType<BeginSpaceLockRemoval>(
            ChooseSpaceAction(device, window, work, SpaceMenuAction.TurnLockOff));
        Assert.Equal(work, removal.SpaceId);
        Assert.Equal("Authenticate to unlock the Work Space in Ohm.", ReadSpaceText(removal.Reason));
        Assert.Equal("Couldn’t change the lock on “Work”", ReadSpaceText(removal.FailureMessage));
        Assert.Equal("“Work” locked again. Try again.", ReadSpaceText(removal.RelockedMessage));

        Unlock(device.Send, device.Workspace, work);
        device.Send(removal.Intent);
        Assert.False(device.Authority.Current.Space(work)!.Settings.RequiresAuthentication);
    }

    /// Asking for a Space question after the Space (or target group) has gone
    /// does nothing and leaves the session unchanged.
    [Fact]
    public void QuestionsAboutAGoneSpaceDoNothing() {
        var (work, gone) = (Fixed(4_400), Fixed(4_401));
        using var device = new TestDevice(SessionOf(
            SpaceOf(work, Fixed(4_410), "Work", tabs: [TabOf(Fixed(4_420))])));
        var window = device.Open(work, (work, Fixed(4_420)));
        var context = new CommandContext(window, PageId: null, InterfaceLayoutDirection.LeftToRight);

        IReadOnlyList<MenuChoice> choices = [
            new SpaceMenuChoice(device.Workspace, gone, SpaceMenuAction.Delete),
            new SpaceMenuChoice(device.Workspace, gone, SpaceMenuAction.DeleteWithSubSpaces),
            new SpaceMenuChoice(device.Workspace, gone, SpaceMenuAction.SeparateFromPrimary),
            new SpaceMenuChoice(device.Workspace, gone, SpaceMenuAction.TurnLockOff),
            new JoinSpaceGroupChoice(device.Workspace, gone, work),
            new JoinSpaceGroupChoice(device.Workspace, work, gone)
        ];
        foreach (var choice in choices) {
            Assert.Empty(device.Send(new ChooseMenuEntry(choice, context)));
        }
    }

    #endregion

    #region Actions - Fixtures

    private static PlatformAction ChooseSpaceAction(TestDevice device, Guid window, Guid spaceId, SpaceMenuAction action) {
        var context = new CommandContext(window, PageId: null, InterfaceLayoutDirection.LeftToRight);
        var change = Assert.Single(device.Send(new ChooseMenuEntry(
            new SpaceMenuChoice(device.Workspace, spaceId, action), context)));
        return Assert.IsType<PlatformActionRequested>(change).Action;
    }

    private static string ReadSpaceText(SettingsText text) => SpaceTextCase((dynamic)text);

    private static string SpaceTextCase(SettingsSpaceQuestionText text) => text.Label.Text;

    private static string SpaceTextCase(SettingsSpaceQuestionNamedText text) =>
        FillSpacePlaceholders(text.Label.Text, text.Argument);

    private static string SpaceTextCase(SettingsSpaceQuestionPairText text) =>
        FillSpacePlaceholders(text.Label.Text, text.First, text.Second);

    private static string SpaceTextCase(SettingsSpaceQuestionCountText text) {
        string category = text.Count == 1 ? "one" : "other";
        string form = SpaceQuestionCatalog.EnglishPlurals(text.Label.Text)?.GetValueOrDefault(category) ?? text.Label.Text;
        return FillSpacePlaceholders(form, text.Argument, text.Count);
    }

    private static string FillSpacePlaceholders(string template, params object[] arguments) {
        int next = 0;
        return SpaceQuestionPlaceholder().Replace(template, match => {
            int index = match.Groups[1].Success ? int.Parse(match.Groups[1].Value, CultureInfo.InvariantCulture) - 1 : next++;
            return Convert.ToString(arguments[index], CultureInfo.InvariantCulture) ?? "";
        });
    }

    private static StringCatalog LoadSpaceQuestionCatalog() {
        for (var directory = new DirectoryInfo(AppContext.BaseDirectory); directory is not null; directory = directory.Parent) {
            string candidate = Path.Combine(directory.FullName, "OhmShared", "Resources", "Localizable.xcstrings");
            if (File.Exists(candidate)) return StringCatalog.Load(candidate);
        }
        throw new InvalidOperationException("OhmShared/Resources/Localizable.xcstrings not found.");
    }

    [GeneratedRegex(@"%(?:(\d+)\$)?(?:@|lld)")]
    private static partial Regex SpaceQuestionPlaceholder();

    #endregion
}
