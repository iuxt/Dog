import Foundation

/// Hold the application open until workers have reaped helpers and removed staging files.
@MainActor
final class FileToolTasks {
    static let shared = FileToolTasks()
    private var running: [UUID: Task<Void, Never>] = [:]
    private var onIdle: (() -> Void)?

    @discardableResult
    func start(_ operation: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        guard onIdle == nil else { return Task {} }
        let id = UUID()
        let task = Task { @MainActor in
            defer {
                running[id] = nil
                if running.isEmpty { onIdle?() }
            }
            if !Task.isCancelled { await operation() }
        }
        running[id] = task
        return task
    }

    func cancelForTermination(whenIdle: @escaping () -> Void) -> Bool {
        guard !running.isEmpty else { return false }
        if onIdle == nil {
            onIdle = whenIdle
            for task in running.values { task.cancel() }
        }
        return true
    }
}
