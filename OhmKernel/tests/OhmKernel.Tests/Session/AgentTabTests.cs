using OhmKernel.Application;
using OhmKernel.Contracts;

using Xunit;

namespace OhmKernel.Tests;

/// The tabs an agent opens stay its own, apart from the person's: they never
/// take what a window shows, a person's commands on their tabs never reach
/// them, and closing them never closes one the person took.
public sealed partial class BrowserContractsTests {
    /// A Space whose window shows one open tab beside two agents' tabs.
    private static (OhmApp App, Engine Engine, Guid Workspace, Guid Window, Guid Space, Guid Mine, Guid Agent, Guid[] Agents, Guid Other)
        AgentTabs() {
        var (document, space, _) = SavedSession();
        var (app, engine, _, workspace, window) = PageHost(document["session"]!);
        var mine = Guid.NewGuid();
        app.Send(new OpenTab(workspace, window, space, mine, new TabContent("https://mine.example/", null, null), TabPlacement.Current,
            null, Shows: true));
        Guid agent = Guid.NewGuid(), another = Guid.NewGuid(), other = Guid.NewGuid();
        Guid[] agents = [Guid.NewGuid(), Guid.NewGuid()];
        foreach (var tab in agents) app.Send(new OpenAgentTab(workspace, space, tab, agent, "https://agent.example/"));
        app.Send(new OpenAgentTab(workspace, space, other, another, "https://other.example/"));
        return (app, engine, workspace, window, space, mine, agent, agents, other);
    }

    private static Guid? Shown(OhmApp app, Guid workspace, Guid window, Guid space) =>
        app.Workspace(workspace).IssuingWindow(window)?.Tab(space);

    private static SpaceState AgentSpace(OhmApp app, Guid workspace, Guid space) =>
        app.Workspace(workspace).Current.Spaces.Single(candidate => candidate.Id == space);

    [Fact]
    public void AnAgentsTabsTakeNothingFromThePerson() {
        var (app, engine, workspace, window, space, mine, agent, agents, _) = AgentTabs();
        using (app) {
            Assert.Equal(mine, Shown(app, workspace, window, space));
            var state = AgentSpace(app, workspace, space);
            var persons = state.Tabs.Where(tab => tab.Placement.IsPersons).Select(tab => tab.Id).ToArray();
            Assert.DoesNotContain(state.Stops().SelectMany(stop => stop.Members), agents.Contains);

            // A page of the agent's that opens another, in front or as a window, gives the agent another tab.
            var page = Guid.NewGuid();
            app.Send(new OpenPage(page, workspace, space, agents[0], window));
            app.Report(engine, new PageCreated(page));
            foreach (Guid? asWindow in new Guid?[] { null, space })
                app.Report(engine, new PageOffered(Guid.NewGuid(), state.ProfileId, page, null, asWindow, "https://popup.example/",
                    Foreground: true));
            app.Drain();
            state = AgentSpace(app, workspace, space);
            Assert.Equal(4, state.Tabs.Count(tab => tab.AgentId == agent && tab.Placement == TabPlacement.Agent));
            Assert.Equal(mine, Shown(app, workspace, window, space));
            Assert.Equal(persons, state.Tabs.Where(tab => tab.Placement.IsPersons).Select(tab => tab.Id));

            // Closing the person's last open tab never falls to an agent's.
            app.Send(new CloseTab(workspace, window, space, mine));
            Assert.DoesNotContain(Shown(app, workspace, window, space) ?? Guid.Empty, agents);
        }
    }

    [Fact]
    public void ClearingThePersonsTabsAndStoringTheSessionLeaveAgentsTabsOut() {
        var (app, _, workspace, window, space, _, _, agents, other) = AgentTabs();
        using (app) {
            app.Send(new ClearCurrentTabs(workspace, window, space, Guid.NewGuid()));
            var state = AgentSpace(app, workspace, space);
            Assert.Superset(new HashSet<Guid>([.. agents, other]), state.Tabs.Select(tab => tab.Id).ToHashSet());
            var stored = StoredSessionCodec.Encode(state).ToJsonString();
            Assert.DoesNotContain("agent.example", stored, StringComparison.Ordinal);
        }
    }

    [Fact]
    public void ALaunchBringsBackTheAgentsTabAWindowShowedAndNoOtherOfTheirs() {
        using var directory = new StorageDirectory();
        Guid window = Guid.NewGuid(), agent = Guid.NewGuid(), seen = Guid.NewGuid(), left = Guid.NewGuid();
        Guid space;
        {
            var (app, workspace, spaces) = DeviceApp(directory);
            using var disposal = app;
            space = SpaceId(spaces[0]!);
            app.Send(new OpenWindow(window, workspace, Saved: true, CopyingWindowId: null, ShowingSpaceId: space, ShowingTabs: [], RestoresTabs: true));
            app.Send(new OpenAgentTab(workspace, space, seen, agent, "https://seen.example/"));
            app.Send(new OpenAgentTab(workspace, space, left, agent, "https://left.example/"));
            app.Send(new ShowTab(window, space, seen));
        }

        var (again, relaunched, _) = DeviceApp(directory);
        using var closing = again;
        var opened = Shown(again.Send(new OpenWindow(window, relaunched, Saved: true, CopyingWindowId: null, ShowingSpaceId: null,
            ShowingTabs: [], RestoresTabs: true)));
        Assert.Equal(seen, ShownTab(opened, space));
        var tabs = AgentSpace(again, relaunched, space).Tabs;
        var back = tabs.Single(tab => tab.Id == seen);
        Assert.Equal((TabPlacement.Agent, agent, "https://seen.example/"), (back.Placement, back.AgentId, back.Url));
        Assert.DoesNotContain(tabs, tab => tab.Id == left);
    }

    [Fact]
    public void ClosingAgentTabsSparesWhatThePersonTookAndWhatAWindowShows() {
        var (app, _, workspace, window, space, mine, agent, agents, other) = AgentTabs();
        using (app) {
            var kept = Guid.NewGuid();
            app.Send(new OpenAgentTab(workspace, space, kept, agent, "https://kept.example/"));
            app.Send(new MoveTab(workspace, space, kept, TabPlacement.Current, null, null, LeavesSplit: false));
            app.Send(new ShowTab(window, space, agents[1]));
            var archived = AgentSpace(app, workspace, space).ArchivedTabs.Count;

            app.Send(new CloseAgentTabs(workspace, window, agent, KeepsShown: true));

            var state = AgentSpace(app, workspace, space);
            var ids = state.Tabs.Select(tab => tab.Id).ToArray();
            Assert.DoesNotContain(agents[0], ids);
            Assert.All([mine, kept], id => Assert.Equal(TabPlacement.Current, state.Tabs.Single(tab => tab.Id == id).Placement));
            Assert.All(state.Tabs.Where(tab => tab.Placement.IsPersons), tab => Assert.Null(tab.AgentId));
            var watched = state.Tabs.Single(tab => tab.Id == agents[1]);
            Assert.Equal((TabPlacement.Agent, agent), (watched.Placement, watched.AgentId));
            Assert.Equal(TabPlacement.Agent, state.Tabs.Single(tab => tab.Id == other).Placement);
            Assert.Equal(agents[1], Shown(app, workspace, window, space));
            Assert.Equal(archived, state.ArchivedTabs.Count);

            // No one but an agent puts a tab among the agents'.
            Assert.Throws<Rejected>(() => app.Send(new MoveTab(workspace, space, mine, TabPlacement.Agent, null, null, LeavesSplit: false)));
        }
    }

    [Fact]
    public void ClosingAgentTabsKeepsTheAgentTabRememberedInAnotherSpace() {
        var (app, _, workspace, window, space, _, agent, agents, _) = AgentTabs();
        using (app) {
            Guid away = Guid.NewGuid(), remembered = Guid.NewGuid();
            app.Send(new CreateSpace(workspace, window, away));
            app.Send(new OpenAgentTab(workspace, away, remembered, agent, "https://remembered.example/"));
            app.Send(new ShowTab(window, away, remembered));
            app.Send(new ShowSpace(window, space));

            app.Send(new CloseAgentTabs(workspace, window, agent, KeepsShown: true));

            Assert.DoesNotContain(AgentSpace(app, workspace, space).Tabs, tab => agents.Contains(tab.Id));
            Assert.Equal(remembered, Shown(app, workspace, window, away));
            var tab = AgentSpace(app, workspace, away).Tabs.Single(candidate => candidate.Id == remembered);
            Assert.Equal((TabPlacement.Agent, agent), (tab.Placement, tab.AgentId));
        }
    }
}
