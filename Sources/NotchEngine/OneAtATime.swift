/// Runs a piece of work that can end up asking for itself again (rebuilding the notches changes a setting, and a
/// settings change rebuilds them). Asked again while it's running, it runs once more afterwards instead of inside
/// itself, which would never end.
@MainActor
final class OneAtATime {
    private var isRunning = false
    private var askedAgain = false
    /// How the follow-up run is started: on a later pass of the main thread, so it can't pile up on this one.
    private let later: (@escaping @MainActor () -> Void) -> Void

    init(later: @escaping (@escaping @MainActor () -> Void) -> Void = { work in Task { @MainActor in work() } }) {
        self.later = later
    }

    func run(_ work: @escaping @MainActor () -> Void) {
        guard !isRunning else {
            askedAgain = true
            return
        }
        isRunning = true
        work()
        isRunning = false
        if askedAgain {
            askedAgain = false
            later { [weak self] in self?.run(work) }
        }
    }
}
