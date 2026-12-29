import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Where the signal handler writes. A handler may do very little, so a thread waits at the other end.
nonisolated(unsafe) private var stopPipe: Int32 = -1

/// `docker stop` sends SIGTERM. Linux drops it when process 1 has no handler, and Docker then waits 10 seconds and kills it.
enum StopSignal {
    /// Runs `body` once, on its own thread, when the server is asked to stop.
    ///
    /// The signal is not ignored or left to Dispatch, because ffmpeg and yt-dlp would inherit that and not stop
    /// when they are told to. A handler is not inherited.
    static func handle(_ body: @escaping @Sendable () -> Void) {
        var ends: [Int32] = [-1, -1]
        guard pipe(&ends) == 0 else { return }
        for end in ends { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
        let reader = ends[0]
        stopPipe = ends[1]
        let thread = Thread {
            // Every other thread may block the signal, so this one takes it.
            var signals = sigset_t()
            sigemptyset(&signals)
            sigaddset(&signals, SIGTERM)
            pthread_sigmask(SIG_UNBLOCK, &signals, nil)
            var byte: UInt8 = 0
            while read(reader, &byte, 1) != 1 {
                guard errno == EINTR else { return }
            }
            body()
        }
        thread.name = "stop-signal"
        thread.start()
        signal(SIGTERM) { _ in
            let before = errno
            var byte: UInt8 = 1
            _ = write(stopPipe, &byte, 1)
            errno = before
        }
    }
}
