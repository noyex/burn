import Foundation
import Testing
@testable import Burn

// MARK: - Options, catalog and ops

struct LayoutEditorOptionsTests {
    @Test func clickActionsOnlyAcceptSafeLinks() {
        #expect(LayoutClickAction.safeLink("https://claude.ai/settings/usage") != nil)
        for unsafe in ["http://example.com", "file:///Applications/Calculator.app", "javascript:alert(1)",
                       "ssh://host", "x-apple.systempreferences:", "https://user:pass@example.com", "https://", "open -a Terminal"] {
            #expect(LayoutClickAction.safeLink(unsafe) == nil, "\(unsafe) must be rejected")
        }
        #expect(LayoutClickAction(stored: "link:file:///etc/passwd") == .none)
        #expect(LayoutClickAction(stored: "run:rm -rf ~") == .none)
        #expect(LayoutClickAction(stored: "screen:") == .none)

        let actions: [LayoutClickAction] = [.none, .openScreen("screen-usage"), .refresh, .copyValue, .showDetails,
                                            .openLink(URL(string: "https://cursor.com/dashboard")!)]
        for action in actions {
            #expect(LayoutClickAction(stored: action.stored) == action)
        }
    }

    @Test func widgetOptionAccessorsRoundTrip() {
        var widget = LayoutWidget(id: "w", kind: .providerTile, source: LayoutSourceRef(domain: .provider, targetId: "claude"),
                                  frame: LayoutFrame(x: 0, y: 0, w: 6, h: 2))
        #expect(widget.style == .neutral)
        #expect(widget.display == .automatic)
        #expect(widget.showsTitle)
        widget.setStyle(.coral)
        widget.setOption(LayoutOptionKey.display, .string("ring"))
        widget.setOption(LayoutOptionKey.hideTitle, .bool(true))
        widget.setClickAction(.refresh)
        #expect(widget.style == .coral)
        #expect(widget.display == .ring)
        #expect(!widget.showsTitle)
        #expect(widget.clickAction == .refresh)
        widget.setStyle(nil)
        widget.setOption(LayoutOptionKey.display, nil)
        widget.setOption(LayoutOptionKey.hideTitle, nil)
        widget.setClickAction(.none)
        #expect(widget.themeRef == nil)
        #expect(widget.options == nil)
        #expect(LayoutStyleToken(surfaceToken: "made-up") == .neutral)
    }

    @Test func limitWidgetsExcludeBarAndRingDisplayStyles() {
        let catalog = LayoutWidgetCatalog.standard()
        for kind in [LayoutWidgetKind.providerCard, .providerTile, .accountCard, .accountGroupSummary] {
            let styles = catalog.displayStyles(for: kind)
            #expect(!styles.contains(.bar), "\(kind) must not offer bar display")
            #expect(!styles.contains(.ring), "\(kind) must not offer ring display")
        }
        #expect(catalog.displayStyles(for: .resourceMetric).contains(.bar))
        #expect(catalog.displayStyles(for: .resourceMetric).contains(.ring))
        for kind in [LayoutWidgetKind.resourceOverview, .proxyStatus] {
            #expect(catalog.displayStyles(for: kind).contains(.bar), "\(kind) keeps bar display")
        }
    }

    @Test func standardCatalogIsSearchableAndEveryItemFits() throws {
        let catalog = LayoutWidgetCatalog.standard(accounts: [.init(id: "claude-work", name: "Work", provider: "claude")])
        #expect(Set(catalog.items.map(\.id)).count == catalog.items.count)
        #expect(catalog.search("cpu").flatMap(\.items).contains { $0.id == "system-cpu" })
        #expect(catalog.search("money").flatMap(\.items).allSatisfy { $0.kind == .spendSummary })
        #expect(catalog.search("zzz-nothing").isEmpty)
        #expect(catalog.search("", category: "system").count == 1)
        #expect(catalog.sources(for: .providerTile).allSatisfy { $0.source.domain == .provider })
        #expect(catalog.sourceTitle(LayoutSourceRef(domain: .provider, targetId: "claude", scope: "5h")) == "Claude")
        #expect(catalog.links.allSatisfy { $0.url.scheme == "https" })

        var doc = LegacyLayoutConverter.defaultDocument(platform: .macos)
        for item in catalog.items {
            doc = try LayoutEditorOps.addItem(item, to: doc, profileId: "profile-default", screenId: "screen-dashboard").document
        }
        #expect(LayoutEngine.validate(doc).isEmpty)
    }

    @Test func slugsNamesAndProfileTemplates() throws {
        #expect(LayoutEditorOps.slug("My Work!") == "my-work")
        #expect(LayoutEditorOps.slug("Zażółć") == "za")
        #expect(LayoutEditorOps.slug("***") == "item")
        #expect(LayoutEditorOps.uniqueName("Screen", existing: ["screen", "Screen 2"]) == "Screen 3")

        let doc = LegacyLayoutConverter.defaultDocument(platform: .macos)
        for template in LayoutEditorOps.ProfileTemplate.allCases {
            let result = try LayoutEditorOps.addProfile(to: doc, name: nil, template: template, basedOn: "profile-default")
            #expect(LayoutEngine.validate(result.document).isEmpty, "\(template)")
            #expect(result.document.activeProfileId == result.profileId)
            let profile = try #require(result.document.profiles.first { $0.id == result.profileId })
            #expect(profile.name == "Profile")
            #expect(profile.screens.contains { $0.kind == .shelf }, "every profile keeps the Shelf")
        }

        let moved = try LayoutEditorOps.moveScreen(in: doc, profileId: "profile-default", screenId: "screen-shelf", by: -10)
        #expect(moved.profiles[0].screens.first?.id == "screen-shelf")
        let unchanged = try LayoutEditorOps.moveScreen(in: doc, profileId: "profile-default", screenId: "screen-shelf", by: 5)
        #expect(unchanged == doc)
    }
}
