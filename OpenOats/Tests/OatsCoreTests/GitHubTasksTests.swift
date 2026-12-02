import Foundation
@testable import OatsCore
import Testing

/// Action items → GitHub issues: reading them from a note, linking issues back, owners, repo routing. (No real issues.)
@Suite struct GitHubTasksTests {
    let note = """
    ## Summary

    We planned the release.

    ## Action Items
    - [ ] Add a 5-minute delay before an invoice is sent [owner:: Rost] [due:: 2026-12-04]
    - [ ] Products table view with search [owner:: Kolya]
    - [x] Already done item
    - [ ] Fix VAT included option ([fynex-agent#3](https://github.com/fynex-ai/fynex-agent/issues/3))
    - [ ] Check checkout branding

    ## Open Questions
    - [ ] Not an action item
    """

    @Test func readsOpenItemsWithOwnerAndDueAndSkipsLinkedOrDoneOnes() {
        let items = GitHubTasks.actionItems(in: note)
        #expect(items.map(\.text) == ["Add a 5-minute delay before an invoice is sent", "Products table view with search",
                                      "Check checkout branding"])
        #expect(items[0].owner == "Rost" && items[0].due == "2026-12-04")
        #expect(items[1].owner == "Kolya" && items[1].due == nil)
        #expect(items[2].owner == nil)
    }

    @Test func linksCreatedIssuesNextToTheirLinesAndThenSkipsThem() {
        let items = GitHubTasks.actionItems(in: note)
        let linked = GitHubTasks.linking(note, [(items[0], "https://github.com/fynex-ai/fynex-agent/issues/12")])
        #expect(linked.contains("[due:: 2026-12-04] ([fynex-agent#12](https://github.com/fynex-ai/fynex-agent/issues/12))"))
        #expect(GitHubTasks.actionItems(in: linked).map(\.text) == ["Products table view with search", "Check checkout branding"])
    }

    @Test func matchesOwnersToLogins() {
        let people = GitHubTasks.people(["Rostislav = rostislavnagimov", "Vova=@vovarov", "broken", "=x"])
        #expect(people == ["Rostislav": "rostislavnagimov", "Vova": "vovarov"])
        #expect(GitHubTasks.login(for: "rost", in: people) == "rostislavnagimov") // a short form of the name
        #expect(GitHubTasks.login(for: "Vova", in: people) == "vovarov")
        #expect(GitHubTasks.login(for: "Lera", in: people) == nil)
        #expect(GitHubTasks.login(for: nil, in: people) == nil)
    }

    @Test func routesEachTaskToAnAllowedRepoAndFallsBackToTheFirst() {
        let allowed = ["fynex-ai/fynex-agent", "fynex-ai/fynex-frontend"]
        #expect(GitHubTasks.parseRepos(#"Sure: ["fynex-frontend", "fynex-ai/fynex-agent"]"#, count: 3, allowed: allowed)
            == ["fynex-ai/fynex-frontend", "fynex-ai/fynex-agent", "fynex-ai/fynex-agent"])
        #expect(GitHubTasks.parseRepos(#"["unknown-repo"]"#, count: 1, allowed: allowed) == ["fynex-ai/fynex-agent"])
        #expect(GitHubTasks.parseRepos("no json", count: 2, allowed: allowed) == ["fynex-ai/fynex-agent", "fynex-ai/fynex-agent"])
    }

    @Test func issueBodySaysWhereTheTaskCameFrom() {
        let item = GitHubTasks.actionItems(in: note)[0]
        let body = GitHubTasks.body(item, meetingTitle: "Daily", date: Date(timeIntervalSince1970: 0), recordedBy: "Vova",
                                    noteURL: "https://github.com/fynex-ai/team-meetings/blob/main/meetings/daily.md")
        #expect(body.hasPrefix("Add a 5-minute delay before an invoice is sent\n"))
        #expect(body.contains("**Owner:** Rost") && body.contains("**Due:** 2026-12-04"))
        #expect(body.contains("[Daily](https://github.com/fynex-ai/team-meetings/blob/main/meetings/daily.md)"))
        #expect(body.contains("recorded by Vova"))
        #expect(GitHubTasks.issueLabel("https://github.com/fynex-ai/fynex-agent/issues/12") == "fynex-agent#12")
    }

    @Test func contextsWithoutGitHubFieldsStillDecode() throws {
        let c = try JSONDecoder().decode(MeetingContext.self, from: Data(#"{"id": "x", "name": "X"}"#.utf8))
        #expect(c.githubRepos.isEmpty && c.githubPeople.isEmpty)
    }
}
