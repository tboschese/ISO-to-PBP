import Foundation

public enum ProcessEvent: Equatable, Sendable {
    case stdout(String)
    case stderr(String)
    case exited(code: Int32)
}

public enum ProcessLaunchError: Error, Equatable, Sendable {
    case notExecutable(URL)
    case launchFailed(String)
}

public protocol ProcessRunning: Sendable {
    /// Streams a child process's output as it is produced.
    ///
    /// Cancelling the consuming task terminates the child. The stream always
    /// ends with `.exited` unless the launch itself threw.
    func stream(executable: URL, arguments: [String]) -> AsyncThrowingStream<ProcessEvent, any Error>
}

/// A generic wrapper over `Process` that streams output in chunks.
///
/// Chunks, not lines, deliberately: PSXPackager animates progress in place with
/// backspaces and can emit ~15 KB within a single line, so a line-oriented
/// reader would report nothing until each phase had already finished. Splitting
/// the stream into logical lines is `TerminalLineAssembler`'s job, downstream.
///
/// Nothing is accumulated — each chunk is handed on and dropped.
public struct ProcessRunner: ProcessRunning {
    /// How long a child gets to honour SIGTERM before it is killed outright.
    public var terminationGracePeriod: Duration

    public init(terminationGracePeriod: Duration = .milliseconds(750)) {
        self.terminationGracePeriod = terminationGracePeriod
    }

    public func stream(
        executable: URL,
        arguments: [String]
    ) -> AsyncThrowingStream<ProcessEvent, any Error> {
        let grace = terminationGracePeriod

        return AsyncThrowingStream { continuation in
            guard FileManager.default.isExecutableFile(atPath: executable.path) else {
                continuation.finish(throwing: ProcessLaunchError.notExecutable(executable))
                return
            }

            let process = Process()
            process.executableURL = executable
            process.arguments = arguments

            let stdout = Pipe()
            let stderr = Pipe()
            process.standardOutput = stdout
            process.standardError = stderr
            process.standardInput = FileHandle.nullDevice

            let state = StreamState()

            func attach(_ pipe: Pipe, as makeEvent: @escaping @Sendable (String) -> ProcessEvent) {
                let decoder = DecoderBox()
                pipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    guard !data.isEmpty else {
                        // Zero bytes means EOF, not idleness.
                        let trailing = decoder.flush()
                        if !trailing.isEmpty { continuation.yield(makeEvent(trailing)) }
                        handle.readabilityHandler = nil
                        if let code = state.markStreamClosed() {
                            continuation.yield(.exited(code: code))
                            continuation.finish()
                        }
                        return
                    }
                    let text = decoder.decode(data)
                    if !text.isEmpty { continuation.yield(makeEvent(text)) }
                }
            }

            attach(stdout, as: ProcessEvent.stdout)
            attach(stderr, as: ProcessEvent.stderr)

            process.terminationHandler = { finished in
                // Do not finish here: the readers may still be draining bytes
                // written just before exit, and losing the tail would lose the
                // error message that explains the exit code.
                if let code = state.markProcessExited(Self.exitCode(of: finished)) {
                    continuation.yield(.exited(code: code))
                    continuation.finish()
                }
            }

            continuation.onTermination = { termination in
                guard case .cancelled = termination else { return }
                Task.detached {
                    await Self.stop(state.handle, after: grace)
                }
            }

            do {
                try process.run()
                state.handle.adopt(process)
            } catch {
                continuation.finish(throwing: ProcessLaunchError.launchFailed(error.localizedDescription))
            }
        }
    }

    /// Normalises a signal death to the shell's `128 + signal` convention.
    ///
    /// `Process.terminationStatus` reports the bare signal number — 15 for
    /// SIGTERM, 9 for SIGKILL — while a shell reports 143 and 137. Every exit
    /// code downstream, including the ones recorded in the captured fixtures,
    /// follows the shell convention, so the translation happens here rather
    /// than leaving two numbering schemes loose in the codebase.
    static func exitCode(of process: Process) -> Int32 {
        switch process.terminationReason {
        case .uncaughtSignal: 128 + process.terminationStatus
        default: process.terminationStatus
        }
    }

    /// Escalates SIGTERM to SIGKILL.
    ///
    /// The order matters and is not the obvious one. PSXPackager honours
    /// SIGTERM promptly but ignores SIGINT outright — a measured run survived
    /// five seconds of it — so `Process.interrupt()` is useless as a fallback
    /// here and SIGKILL is the only thing left that always works.
    static func stop(_ handle: ProcessHandle, after grace: Duration) async {
        guard handle.terminate() else { return }
        try? await Task.sleep(for: grace)
        handle.kill()
    }
}

// MARK: - Sendable boxes
//
// `Process` and the decoder are mutable references shared between the pipe
// callbacks, the termination handler and the cancellation task. They are boxed
// with a lock rather than made into actors so the readability callbacks stay
// synchronous and cannot reorder output.

final class ProcessHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?

    func adopt(_ process: Process) {
        lock.withLock { self.process = process }
    }

    /// Returns false when there is nothing left to signal.
    func terminate() -> Bool {
        lock.withLock {
            guard let process, process.isRunning else { return false }
            process.terminate()
            return true
        }
    }

    func kill() {
        lock.withLock {
            guard let process, process.isRunning else { return }
            Foundation.kill(process.processIdentifier, SIGKILL)
        }
    }
}

private final class StreamState: @unchecked Sendable {
    private let lock = NSLock()
    private var closedStreams = 0
    private var exitCode: Int32?
    private var finished = false

    let handle = ProcessHandle()

    /// Returns the exit code once both pipes are drained and the process has
    /// reaped, and only the first time — whichever of the three arrives last
    /// is the one that gets to finish the stream.
    func markStreamClosed() -> Int32? {
        lock.withLock {
            closedStreams += 1
            return readyToFinishLocked()
        }
    }

    func markProcessExited(_ code: Int32) -> Int32? {
        lock.withLock {
            exitCode = code
            return readyToFinishLocked()
        }
    }

    private func readyToFinishLocked() -> Int32? {
        guard !finished, closedStreams == 2, let exitCode else { return nil }
        finished = true
        return exitCode
    }
}

private final class DecoderBox: @unchecked Sendable {
    private let lock = NSLock()
    private var decoder = IncrementalUTF8Decoder()

    func decode(_ data: Data) -> String {
        lock.withLock { decoder.decode(data) }
    }

    func flush() -> String {
        lock.withLock { decoder.flush() }
    }
}
