import Foundation

extension LibraryStore {
    /// How long an answer about whether YouTube still has a video counts.
    static let availabilityPeriod: TimeInterval = 90 * 24 * 60 * 60

    /// Videos that still need something from YouTube, newest in the library first. A video in `retries` waits its turn.
    /// `settled` lists retries that nothing in the library needs any more.
    func youTubeJobs(retries: BackgroundRetryList, now: Date = Date()) throws -> (jobs: [YouTubeJob], settled: Set<String>) {
        var jobs: [String: YouTubeJob] = [:]
        func add(videoID: String, webpageURL: String, _ change: (inout YouTubeJob) -> Void) {
            guard var job = YouTubeJob(videoID: videoID, webpageURL: webpageURL),
                  !retries.isWaiting(job.key, now: now) else { return }
            job = jobs[job.key] ?? job
            change(&job)
            jobs[job.key] = job
        }
        let due = retries.dueKeys(now: now)
        let dueIDs = due.compactMap { $0.hasPrefix("id:") ? String($0.dropFirst(3)) : nil }

        for target in try tagFetchQueue() + tagFetchTargets(matchingKeys: due) {
            add(videoID: target.videoID, webpageURL: target.webpageURL) {
                if !$0.tagRows.contains(target.id) { $0.tagRows.append(target.id) }
            }
        }
        for target in try commentFetchQueue() + commentTargets(youtubeIDs: dueIDs) {
            add(videoID: target.youtubeID, webpageURL: target.webpageURL) { $0.comments = target }
        }
        for target in try thumbnailFetchQueue().pending + thumbnailFetchTargets(matchingKeys: due) {
            add(videoID: target.videoID, webpageURL: target.webpageURL) {
                if !$0.thumbnailRows.contains(target.id) { $0.thumbnailRows.append(target.id) }
            }
        }
        // A video that only needs comments has no row above, so its place comes from the rows that share its id.
        let rows = try rowsByYouTubeID()
        func place(_ job: YouTubeJob) -> Int64 { max(job.newestRow, rows[job.youtubeID] ?? 0) }
        return (
            jobs.values.sorted { (place($0), $0.key) > (place($1), $1.key) },
            due.subtracting(jobs.keys)
        )
    }

    /// The next video to check, and when. One visit at a time is spread evenly over `period`, so a large library
    /// never causes a burst, not even after the server was off for a while. `waiting` holds videos that gave no answer.
    func nextAvailabilityCheck(
        period: TimeInterval = LibraryStore.availabilityPeriod,
        waiting: BackgroundRetryList = BackgroundRetryList(),
        now: Date = Date()
    ) throws -> (job: YouTubeJob, at: Date)? {
        let queue = try availabilityQueue(now: now)
        guard let job = queue.lazy
            .compactMap({ YouTubeJob(videoID: $0.videoID, webpageURL: $0.webpageURL) })
            .first(where: { !waiting.isWaiting($0.key, now: now) }) else { return nil }
        let videos = try connection.queryInt64(
            "SELECT COUNT(DISTINCT trim(video_id)) FROM videos WHERE trim(COALESCE(video_id, '')) != ''"
        )
        let last = try connection.prepare("SELECT MAX(checked_at) FROM youtube_availability WHERE checked_at <= ?")
        last.bind(1, now.timeIntervalSince1970)
        let newest = try last.step() ? last.columnDouble(0) : nil
        guard let newest else { return (job, now) }
        return (job, max(now, Date(timeIntervalSince1970: newest + period / Double(max(videos, 1)))))
    }

    private func rowsByYouTubeID() throws -> [String: Int64] {
        let statement = try connection.prepare(
            "SELECT trim(video_id), MAX(id) FROM videos WHERE trim(COALESCE(video_id, '')) != '' GROUP BY trim(video_id)"
        )
        var rows: [String: Int64] = [:]
        while try statement.step() {
            rows[statement.columnString(0) ?? ""] = statement.columnInt(1)
        }
        return rows
    }
}
