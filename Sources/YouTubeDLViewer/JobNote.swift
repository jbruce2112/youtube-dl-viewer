/// What a background job says in the sidebar when it is not running.
struct JobNote: Equatable {
    var text: String
    /// False when the job finished and anything left over is retried on its own, so the sidebar can fold it away.
    var needsAttention: Bool

    static func done(_ text: String) -> JobNote {
        JobNote(text: text, needsAttention: false)
    }

    static func attention(_ text: String) -> JobNote {
        JobNote(text: text, needsAttention: true)
    }
}
