import Foundation
import os
import Testing
@testable import MoePeek

struct OCRExecutorTests {
    private final class FakeBackend: @unchecked Sendable {
        let id: Int
        let prefersCPU: Bool
        init(id: Int, prefersCPU: Bool) {
            self.id = id
            self.prefersCPU = prefersCPU
        }
    }

    private final class BackendFactory: @unchecked Sendable {
        private let state = OSAllocatedUnfairLock(initialState: 0)
        func make(preferCPU: Bool) -> FakeBackend {
            let nextID = state.withLock { count -> Int in
                count += 1
                return count
            }
            return FakeBackend(id: nextID, prefersCPU: preferCPU)
        }
    }

    @Test func timeoutRetiresWedgedBackendSwitchesToCPUAndUnblocksRetry() async throws {
        let factory = BackendFactory()
        let executor = OCRExecutor<FakeBackend>(
            coldStartTimeout: 10,
            warmTimeout: 10,
            cancelledDrainGrace: 0.2,
            makeBackend: { factory.make(preferCPU: $0) }
        )

        let wedgedGate = DispatchSemaphore(value: 0)
        defer { wedgedGate.signal() }

        do {
            _ = try await executor.run(timeout: 0.05) { backend in
                #expect(backend.id == 1)
                #expect(!backend.prefersCPU)
                // Simulate a synchronous Vision/e5rt call that ignores cancellation.
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    DispatchQueue.global().async {
                        wedgedGate.wait()
                        continuation.resume()
                    }
                }
                return "late"
            }
            Issue.record("Expected timeout")
        } catch AppleOCREngine.RecognitionError.timeout {}

        // Immediate retry must NOT fail with alreadyInProgress and must use a fresh CPU backend.
        let retry = try await executor.run(timeout: 1.0) { backend in
            #expect(backend.id == 2)
            #expect(backend.prefersCPU)
            return "recovered"
        }
        #expect(retry.value == "recovered")
    }

    @Test func lateUnwindOfRetiredBackendDoesNotReleaseNewerAttemptSlot() async throws {
        let factory = BackendFactory()
        let executor = OCRExecutor<FakeBackend>(
            coldStartTimeout: 10,
            warmTimeout: 10,
            cancelledDrainGrace: 0.2,
            makeBackend: { factory.make(preferCPU: $0) }
        )

        let firstUnwind = DispatchSemaphore(value: 0)
        let secondStarted = AsyncStream<Void>.makeStream()
        let secondRelease = DispatchSemaphore(value: 0)
        defer {
            firstUnwind.signal()
            secondRelease.signal()
        }

        do {
            _ = try await executor.run(timeout: 0.05) { _ in
                await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                    DispatchQueue.global().async {
                        firstUnwind.wait()
                        c.resume()
                    }
                }
                return "first"
            }
        } catch AppleOCREngine.RecognitionError.timeout {}

        let secondTask = Task {
            try await executor.run(timeout: 5.0) { _ in
                secondStarted.continuation.yield(())
                secondStarted.continuation.finish()
                await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                    DispatchQueue.global().async {
                        secondRelease.wait()
                        c.resume()
                    }
                }
                return "second"
            }
        }
        for await _ in secondStarted.stream { break }

        // Now let the first timed-out attempt unwind.
        firstUnwind.signal()
        try await Task.sleep(for: .milliseconds(50))

        // A third concurrent (uncancelled) attempt must still see the second attempt as busy.
        do {
            _ = try await executor.run(timeout: 1.0) { _ in "third" }
            Issue.record("Expected alreadyInProgress while second attempt holds slot")
        } catch AppleOCREngine.RecognitionError.alreadyInProgress {}

        secondRelease.signal()
        let secondOutcome = try await secondTask.value
        #expect(secondOutcome.value == "second")
    }

    @Test func cancelledAttemptThatUnwindsQuicklyReusesWarmedBackend() async throws {
        let factory = BackendFactory()
        let executor = OCRExecutor<FakeBackend>(
            coldStartTimeout: 10,
            warmTimeout: 10,
            cancelledDrainGrace: 1.0,
            makeBackend: { factory.make(preferCPU: $0) }
        )

        let started = AsyncStream<Void>.makeStream()
        let finishFirst = DispatchSemaphore(value: 0)
        defer { finishFirst.signal() }

        let firstTask = Task {
            try await executor.run(timeout: 5.0) { _ in
                started.continuation.yield(())
                started.continuation.finish()
                await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                    DispatchQueue.global().async {
                        finishFirst.wait()
                        c.resume()
                    }
                }
                return "first"
            }
        }
        for await _ in started.stream { break }

        firstTask.cancel()
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(40)) {
            finishFirst.signal()
        }

        let second = try await executor.run(timeout: 1.0) { backend in
            #expect(backend.id == 1)
            #expect(!backend.prefersCPU)
            return "reused"
        }
        #expect(second.value == "reused")
    }

    @Test func cancelledAttemptStillWedgedPastGraceIsRetired() async throws {
        let factory = BackendFactory()
        let executor = OCRExecutor<FakeBackend>(
            coldStartTimeout: 10,
            warmTimeout: 10,
            cancelledDrainGrace: 0.08,
            makeBackend: { factory.make(preferCPU: $0) }
        )

        let started = AsyncStream<Void>.makeStream()
        let wedged = DispatchSemaphore(value: 0)
        defer { wedged.signal() }

        let firstTask = Task {
            try await executor.run(timeout: 5.0) { _ in
                started.continuation.yield(())
                started.continuation.finish()
                await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                    DispatchQueue.global().async {
                        wedged.wait()
                        c.resume()
                    }
                }
                return "first"
            }
        }
        for await _ in started.stream { break }

        firstTask.cancel()

        let second = try await executor.run(timeout: 1.0) { backend in
            #expect(backend.id == 2)
            #expect(backend.prefersCPU)
            return "replaced"
        }
        #expect(second.value == "replaced")
    }

    @Test func uncancelledConcurrentAttemptStillThrowsAlreadyInProgress() async throws {
        let factory = BackendFactory()
        let executor = OCRExecutor<FakeBackend>(
            coldStartTimeout: 10,
            warmTimeout: 10,
            cancelledDrainGrace: 0.2,
            makeBackend: { factory.make(preferCPU: $0) }
        )

        let started = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }

        let firstTask = Task {
            try await executor.run(timeout: 5.0) { _ in
                started.continuation.yield(())
                started.continuation.finish()
                await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                    DispatchQueue.global().async {
                        release.wait()
                        c.resume()
                    }
                }
                return "first"
            }
        }
        for await _ in started.stream { break }

        do {
            _ = try await executor.run(timeout: 1.0) { _ in "second" }
            Issue.record("Expected alreadyInProgress")
        } catch AppleOCREngine.RecognitionError.alreadyInProgress {}

        release.signal()
        _ = try await firstTask.value
    }
}
