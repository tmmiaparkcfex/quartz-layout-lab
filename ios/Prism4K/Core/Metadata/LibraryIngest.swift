import Foundation

extension MediaKey {
    // search/multi has no episode parameter. Reuse the same series match
    // across episodes but never conflate series with film or different years.
    var searchSlot: String { "\(title.normalizedTitle.fingerprint)-\(year ?? 0)-\(series ? "tv":"any")" }
}

private actor IngestGate {
    // Shared across all concurrent sources. Equal keys take turns so that
    // the second worker sees the first worker's atomic cache write.
    private var active = Set<String>()
    private var waiters = [CheckedContinuation<Void,Never>]()
    private var retryAfter = Date.distantPast
    let limit: Int
    init(_ limit: Int) { self.limit = limit }

    func run<T>(_ key: String, operation: @Sendable () async throws -> T) async -> T? {
        while !Task.isCancelled && (active.count >= limit || active.contains(key)) {
            await withCheckedContinuation { waiters.append($0) }
        }
        guard !Task.isCancelled, Date() >= retryAfter else { return nil }
        active.insert(key)
        defer {
            active.remove(key)
            let pending = waiters
            waiters.removeAll()
            for continuation in pending { continuation.resume() }
        }
        do { return try await operation() }
        catch PrismError.quota { retryAfter = Date().addingTimeInterval(30); return nil }
        catch { return nil }
    }
}

struct LibraryIngest {
    private let searches = IngestGate(6)
    private let details = IngestGate(2)
    private let preloads = IngestGate(2)
    private struct Match {
        let original: Movie
        let media: MediaKey
        let card: Movie

        func localized(_ value: Movie) -> Movie {
            var m = value
            m.localID = original.id
            m.best_spec = original.best_spec
            m.has_magnet = original.has_magnet
            m.has_magnet_fallback = original.has_magnet_fallback
            m.magnet_seeders = original.magnet_seeders
            m.alive_4k_count = original.alive_4k_count
            m.poster_url = m.poster_url ?? original.poster_url
            if m.media_type == "tv" {
                let s = original.fileSeason ?? media.season ?? 1
                let e = original.fileEpisode ?? media.episode ?? 1
                m.fileSeason = s
                m.fileEpisode = e
                var seasons = m.seasons ?? []
                if let i = seasons.firstIndex(where:{ $0.number == s }) {
                    if !seasons[i].episodes.contains(where:{ $0.number == e }) {
                        seasons[i].episodes.append(Episode(episode_number:e))
                    }
                } else { seasons.append(Season(season_number:s,episodes:[Episode(episode_number:e)])) }
                m.seasons = seasons
            }
            return m
        }
    }

    // Publish is the only boundary with the main actor and checks ownership
    // again after each await. No source credentials cross into the scraper.
    typealias Publish = @MainActor @Sendable (Movie) -> Bool
    typealias Warm = @MainActor @Sendable (Movie) async -> Void
    func run(_ entries: [Movie], scraper: BuiltInTMDBScraper,
             publish: @escaping Publish, warm: @escaping Warm) async {
        let (stream, pipe) = AsyncStream<Match>.makeStream()
        async let enrichment: Void = enrich(stream,scraper:scraper,publish:publish,warm:warm)
        var seen = Set<String>()
        var input = entries.filter { seen.insert($0.id).inserted }.makeIterator()
        await withTaskGroup(of:Match?.self) { group in
            func enqueue() {
                guard !Task.isCancelled, let movie = input.next() else { return }
                group.addTask {
                    guard !Task.isCancelled else { return nil }
                    var key = ReleaseName(movie.title).media
                    key.season = movie.fileSeason ?? key.season
                    key.episode = movie.fileEpisode ?? key.episode
                    let media = key
                    guard let card = await searches.run(media.searchSlot,operation:{
                        try await scraper.quickMatch(media)
                    }) else { return nil }
                    return Match(original:movie,media:media,card:card)
                }
            }
            for _ in 0..<6 { enqueue() }
            for await result in group {
                guard !Task.isCancelled else { group.cancelAll(); break }
                if let hit = result, await publish(hit.localized(hit.card)) { pipe.yield(hit) }
                enqueue()
            }
        }
        pipe.finish()
        await enrichment
    }

    private func enrich(_ stream: AsyncStream<Match>, scraper: BuiltInTMDBScraper,
                        publish: @escaping Publish, warm: @escaping Warm) async {
        let (movies, pipe) = AsyncStream<Movie>.makeStream()
        async let warming: Void = consume(movies) { movie in
            _ = await preloads.run(Selection(movie:movie).initialPart.key.slot) { await warm(movie) }
        }
        await consume(stream) { hit in
            let key = hit.card.id + "-s\(hit.media.season ?? 1)"
            let result = await details.run(key) { try await scraper.complete(hit.card,media:hit.media) }
            guard !Task.isCancelled else { return }
            let movie = hit.localized(result ?? hit.card)
            if result != nil, !(await publish(movie)) { return }
            pipe.yield(movie)
        }
        pipe.finish()
        await warming
    }

    private func consume<T>(_ stream: AsyncStream<T>, _ operation: @escaping @Sendable (T) async -> Void) async {
        await withTaskGroup(of:Void.self) { group in
            var count = 0
            for await item in stream {
                if count == 2 { await group.next(); count -= 1 }
                guard !Task.isCancelled else { break }
                group.addTask(priority:.background) { await operation(item) }
                count += 1
            }
        }
    }
}
