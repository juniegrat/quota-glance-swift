import BackgroundTasks
import Foundation
import WidgetKit

/// The app's single model instance.
///
/// Background launches have no SwiftUI scene, so the refresh handler needs a model it can reach
/// without one. Both paths share this instance rather than each building their own.
@MainActor
enum AppEnvironment {
    static let model = MobileModel()
}

/// Keeps the widget's numbers from going stale while the app is closed.
///
/// iOS decides when — and whether — this actually runs, so nothing in the app may depend on it
/// having happened. It is a best-effort top-up, not a schedule.
enum BackgroundRefresh {
    static let taskIdentifier = "local.quotaglance.mobile.refresh"

    /// Must be called before app launch finishes, which is why it lives in `App.init`.
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier, using: nil) { task in
            // BGTaskScheduler delivers launch handlers on the main queue, so this closure already
            // runs on the main actor's executor. `BGTask` is not Sendable and the compiler cannot
            // see that, hence the explicit transfer: the reference is handed to the main actor once
            // and is never touched from anywhere else.
            let transfer = UncheckedTransfer(task)
            MainActor.assumeIsolated { handle(transfer.value) }
        }
    }

    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: taskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    @MainActor
    private static func handle(_ task: BGTask) {
        // Re-arm first: if the refresh below expires or throws, the chain must not end here.
        schedule()

        let work = Task { @MainActor in
            await AppEnvironment.model.refresh()
            WidgetCenter.shared.reloadAllTimelines()
            task.setTaskCompleted(success: !Task.isCancelled)
        }
        // The system reclaims the task on expiry; cancel rather than be killed mid-write.
        task.expirationHandler = { work.cancel() }
    }
}

/// Carries a non-Sendable value across one isolation boundary the caller has reasoned about.
///
/// Only sound when the value is genuinely handed over — the sender must not keep using it.
private struct UncheckedTransfer<Value>: @unchecked Sendable {
    let value: Value

    init(_ value: Value) {
        self.value = value
    }
}
