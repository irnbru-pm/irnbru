import AppKit
import Testing

// AppKit posts run-loop stops while tracking clicks and dismissing modal
// panels. Give it a nested loop so a stop cannot exit Swift Testing's
// main executor with a successful status before the suite has finished.
struct AppKitTestLoop: SuiteTrait, TestScoping {
    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        let loop = Loop()
        await loop.start()
        defer { RunLoop.main.perform { MainActor.assumeIsolated { loop.finished = true } } }
        try await function()
    }

    @MainActor private final class Loop {
        var finished = false

        func start() async {
            await withCheckedContinuation { ready in
                RunLoop.main.perform {
                    MainActor.assumeIsolated {
                        ready.resume()
                        while !self.finished {
                            CFRunLoopRunInMode(.defaultMode, .greatestFiniteMagnitude, true)
                        }
                    }
                }
            }
        }
    }
}
