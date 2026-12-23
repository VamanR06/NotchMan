import Foundation
import NotchKit

/// News about your sessions, waiting for a quiet moment to be said: gathered for two seconds so three at once are one
/// sentence, never over you or over an answer, and dropped once it's old or no longer true.
@MainActor
final class SpokenUpdates {
    /// Someone's talking (you, or an answer).
    var isBusy: (SpokenUpdate.Kind) -> Bool = { _ in false }
    var say: (String) -> Void = { _ in }

    static let settle: TimeInterval = 2
    static let lifetime: TimeInterval = 45
    /// An answer you asked for is worth saying for longer.
    static let replyLifetime: TimeInterval = 300

    private var waiting: [(update: SpokenUpdate, since: Date)] = []
    private var pump: Task<Void, Never>?

    func add(_ update: SpokenUpdate, now: Date = Date()) {
        waiting.append((update, now))
        guard pump == nil else { return }
        pump = Task { [weak self] in
            while let self, !self.waiting.isEmpty {
                try? await Task.sleep(for: .milliseconds(500))
                self.flush()
            }
            self?.pump = nil
        }
    }

    /// Says what's ready, if it's quiet.
    func flush(now: Date = Date()) {
        waiting.removeAll {
            !$0.update.isCurrent()
                || now.timeIntervalSince($0.since) > ($0.update.kind == .reply ? Self.replyLifetime : Self.lifetime)
        }
        guard let newest = waiting.map(\.since).max(), now.timeIntervalSince(newest) >= Self.settle else { return }
        let ready = waiting.map(\.update).filter { !isBusy($0.kind) }
        guard !ready.isEmpty else { return }
        waiting.removeAll { !isBusy($0.update.kind) }
        say(Self.sentence(ready))
    }

    /// Stuck first, then who needs you, then answers, then who's done; one line per session in each.
    static func sentence(_ updates: [SpokenUpdate]) -> String {
        var parts: [String] = []
        let asking = Set(updates.filter { $0.kind == .asks }.map(\.sessionID))
        for (kind, several) in [(SpokenUpdate.Kind.stuck, "look stuck"), (.asks, "need you"), (.reply, ""), (.done, "are done")] {
            var seen = Set<String>()
            let these = updates.filter {
                $0.kind == kind && !(kind == .done && asking.contains($0.sessionID))
                    && (kind == .reply || seen.insert($0.sessionID).inserted)
            }
            if these.count == 1 || kind == .reply {
                parts += these.map(\.line)
            } else if !these.isEmpty {
                parts.append("\(list(these.map(\.who))) \(several).")
            }
        }
        return parts.joined(separator: " ")
    }

    /// "a", "a and b", "a, b and c".
    private static func list(_ names: [String]) -> String {
        guard names.count > 1, let last = names.last else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + last
    }
}
