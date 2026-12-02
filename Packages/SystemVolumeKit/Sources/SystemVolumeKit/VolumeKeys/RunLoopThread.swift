import CoreFoundation
import Foundation

/// A dedicated thread that runs a CFRunLoop for the life of the process. Idle cost is one parked
/// thread blocked in the kernel. The event tap lives here so a busy main thread can never delay
/// the tap's callback (which would make macOS disable the tap and stall input meanwhile).
final class RunLoopThread: Sendable {
    static let eventTap = RunLoopThread(name: "SystemVolumeKit.EventTap")

    // CFRunLoop is thread-safe for the calls made on it from other threads here
    // (CFRunLoopPerformBlock and CFRunLoopWakeUp).
    nonisolated(unsafe) private let runLoop: CFRunLoop

    private init(name: String) {
        final class Handoff: @unchecked Sendable {
            var runLoop: CFRunLoop?
            let ready = DispatchSemaphore(value: 0)
        }
        let handoff = Handoff()
        let thread = Thread {
            let runLoop = CFRunLoopGetCurrent()!
            // A run loop with no sources returns immediately; this never-signalled source keeps it parked.
            var context = CFRunLoopSourceContext()
            context.perform = { _ in }
            CFRunLoopAddSource(runLoop, CFRunLoopSourceCreate(nil, 0, &context), .commonModes)
            handoff.runLoop = runLoop
            handoff.ready.signal()
            while true {
                CFRunLoopRun()
            }
        }
        thread.name = name
        thread.qualityOfService = .userInteractive
        thread.start()
        // One-time wait (microseconds) for the thread to publish its run loop.
        handoff.ready.wait()
        runLoop = handoff.runLoop!
    }

    /// Runs `block` on this thread, asynchronously, in submission order.
    func perform(_ block: @escaping @Sendable () -> Void) {
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue, block)
        CFRunLoopWakeUp(runLoop)
    }
}
