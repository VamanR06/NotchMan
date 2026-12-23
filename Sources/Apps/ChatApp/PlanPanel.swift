import AppKit
import SwiftUI
import NotchKit

/// Claude's plan from plan mode, rendered beside the session: the whole file (`~/.claude/plans/…md`), read again as
/// Claude edits it. Opens on its own when Claude asks you to approve the plan, so you read it while you decide.
struct PlanPanel: View {
    let path: String
    let openInEditor: (String) -> Void
    let close: () -> Void
    @State private var text: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "list.bullet.clipboard").font(.system(size: 10.5)).foregroundStyle(.orange)
                Text("Plan").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white.opacity(0.9))
                Spacer(minLength: 4)
                Button { openInEditor(path) } label: {
                    Image(systemName: "arrow.up.forward.square").font(.system(size: 10.5))
                }
                .buttonStyle(.plain).foregroundStyle(.white.opacity(0.5)).help("Open the plan file")
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 9.5, weight: .semibold))
                }
                .buttonStyle(.plain).foregroundStyle(.white.opacity(0.5)).help("Hide the plan")
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            NotchDivider()
            ScrollView(.vertical) {
                Group {
                    if let text, !text.isEmpty {
                        MarkdownView(text: text)
                    } else {
                        Text(text == nil ? "Reading the plan…" : "The plan is empty so far.")
                            .font(.system(size: 11)).foregroundStyle(.white.opacity(0.45))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
            .scrollContentBackground(.hidden)
        }
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(white: 0.06)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(.white.opacity(0.1)))
        // Re-read whenever the file changes (Claude edits its plan as you talk it over).
        .task(id: path) {
            var seen: Date?
            while !Task.isCancelled {
                let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
                if modified != seen || text == nil {
                    seen = modified
                    let read = try? String(contentsOfFile: path, encoding: .utf8)
                    if read != text { text = read ?? "" }
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}
