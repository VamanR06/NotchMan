import Testing
@testable import ChatApp

/// Tables as Claude Code 2.1 draws them in the terminal (its renderer: `┌─┬─┐`, `│ cell │`, `├─┼─┤` between
/// every row, `└─┴─┘`; or `Header: value` rows split by `─` when the box doesn't fit).
@MainActor @Suite struct TerminalMarkdownTests {
    @Test func aBoxedTableBecomesMarkdown() {
        let screen = """
        Here's the comparison:

        ┌──────────┬───────┐
        │   Tool   │ Speed │
        ├──────────┼───────┤
        │ ripgrep  │ fast  │
        ├──────────┼───────┤
        │ grep     │ slow  │
        └──────────┴───────┘

        Use ripgrep.
        """
        #expect(TerminalMarkdown.unrender(screen) == """
        Here's the comparison:

        | Tool | Speed |
        | --- | --- |
        | ripgrep | fast |
        | grep | slow |

        Use ripgrep.
        """)
        let doc = MarkdownDocument.parse(TerminalMarkdown.unrender(screen))
        #expect(doc.blocks.contains(.table(header: ["Tool", "Speed"], alignments: [.leading, .leading],
                                           rows: [["ripgrep", "fast"], ["grep", "slow"]])))
    }

    @Test func wrappedCellsJoinBackIntoOneRow() {
        let screen = """
        ┌──────┬────────────────┐
        │ File │     Change     │
        ├──────┼────────────────┤
        │ a.sw │ Adds the clip  │
        │      │ and the fade   │
        ├──────┼────────────────┤
        │ b.sw │ Dock order     │
        └──────┴────────────────┘
        """
        #expect(TerminalMarkdown.unrender(screen) == """
        | File | Change |
        | --- | --- |
        | a.sw | Adds the clip and the fade |
        | b.sw | Dock order |
        """)
    }

    @Test func aTableStillComingInEndsWhereTheScreenDoes() {
        let screen = """
        ┌─────┬─────┐
        │ A   │ B   │
        ├─────┼─────┤
        │ 1   │ 2   │
        """
        #expect(TerminalMarkdown.unrender(screen) == "| A | B |\n| --- | --- |\n| 1 | 2 |")
    }

    @Test func aStackedTableBecomesMarkdown() {
        let screen = """
        Results:
        Tool: ripgrep
        Notes: fast, respects
          .gitignore
        ────────────────────────────────────────
        Tool: grep
        Notes: everywhere
        Done.
        """
        #expect(TerminalMarkdown.unrender(screen) == """
        Results:

        | Tool | Notes |
        | --- | --- |
        | ripgrep | fast, respects .gitignore |
        | grep | everywhere |

        Done.
        """)
    }

    @Test func theLiveReplyKeepsATableThroughItsSeparators() {
        let screen = [
            "⏺ Here they are:",
            "  ┌─────┬─────┐",
            "  │ A   │ B   │",
            "  ├─────┼─────┤",
            "  │ 1   │ 2   │",
            "  └─────┴─────┘",
            "  Tool: rg",
            "  ────────────────────────────────────────",
            "  Tool: grep",
            "",
            "✻ Pondering… (esc to interrupt)",
        ]
        let live = AgentTerminal.liveReply(screen)
        #expect(live?.contains("└─────┴─────┘") == true)
        #expect(live?.hasSuffix("Tool: grep") == true)
        #expect(TerminalMarkdown.unrender(live ?? "").contains("| rg |\n| grep |"))
    }

    @Test func ordinaryTextIsLeftAlone() {
        let text = "Note: this is just a sentence.\n\n- a list\n- More: here\n\n────────\n"
        #expect(TerminalMarkdown.unrender(text) == text)
    }
}
