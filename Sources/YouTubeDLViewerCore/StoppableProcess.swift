#if os(macOS) || os(Linux)
import Foundation

extension Process {
    /// Starts the program so that `terminate()` works. A program inherits the signals its thread blocks, and on Linux
    /// the threads that run this work can block the one that `terminate()` sends. The program then never sees it.
    func runStoppable() throws {
        var signals = sigset_t()
        var before = sigset_t()
        sigemptyset(&signals)
        sigaddset(&signals, SIGTERM)
        pthread_sigmask(SIG_UNBLOCK, &signals, &before)
        defer { pthread_sigmask(SIG_SETMASK, &before, nil) }
        try run()
    }
}
#endif
