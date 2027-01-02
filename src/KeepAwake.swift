#if canImport(Sparkle)
import Combine
import Foundation
import IOKit.pwr_mgt

@MainActor
final class KeepAwake: ObservableObject {
    private var assertion: IOPMAssertionID? {
        willSet { objectWillChange.send() }
    }
    @Published private(set) var error: String?
    var isEnabled: Bool { assertion != nil }
    private let create: (inout IOPMAssertionID) -> IOReturn
    private let release: (IOPMAssertionID) -> IOReturn

    init(create: @escaping (inout IOPMAssertionID) -> IOReturn = { id in
        IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                    IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                    "Dog Keep Awake" as CFString, &id)
    }, release: @escaping (IOPMAssertionID) -> IOReturn = IOPMAssertionRelease) {
        self.create = create
        self.release = release
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        if let assertion {
            guard release(assertion) == kIOReturnSuccess else {
                error = "无法关闭保持唤醒"
                return
            }
            self.assertion = nil
        } else {
            var id = IOPMAssertionID(kIOPMNullAssertionID)
            guard create(&id) == kIOReturnSuccess else {
                error = "无法开启保持唤醒"
                return
            }
            assertion = id
        }
        error = nil
    }

    deinit {
        if let assertion { _ = release(assertion) }
    }
}
#endif
