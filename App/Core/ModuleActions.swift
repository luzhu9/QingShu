import CoreKit

// Registered metadata stays resident; the closures creating panels only run on demand.
@MainActor final class ModuleActions: FeatureModule {
    private let dispatch: (String) -> Void, onStop: () -> Void
    init(dispatch: @escaping (String) -> Void, onStop: @escaping () -> Void = {}) {
        self.dispatch = dispatch; self.onStop = onStop
    }
    func perform(_ command: String) { dispatch(command) }
    func stop() { onStop() }
}
