import Foundation

struct HomeCuratorResult {
    let heroPool: [Movie]
    let shelves: [Shelf]
    let live: [LiveChannel]
    let usesSeed: Bool
    let onlyLive: Bool
}

/// Single source of truth for the flagship home screen.
/// - No real user source: curated offline seed + online discovery, plus any
///   simulator fixture channels for the screenshot harness.
/// - With real on-demand sources: every built-in/demo/discovery title is
///   removed immediately; only playable user media remains.
/// - With only real live sources: no fake 3D movie stage, only the live hall.
enum HomeCurator {
    static func unique(_ movies: [Movie]) -> [Movie] {
        var seen = Set<String>()
        return movies.filter { seen.insert($0.id).inserted }
    }

    static func curate(home: Home, userMovies: [Movie], live: [LiveChannel],
                       fixtures: [Movie] = [], hasRealUserSource: Bool? = nil) -> HomeCuratorResult {
        let realSource = hasRealUserSource ?? !userMovies.isEmpty
        if realSource {
            let playable = unique(userMovies.filter { $0.eligible && $0.title.nonEmpty != nil })
            if playable.isEmpty {
                // Pure live subscription: never force channel logos into the 3D film stage.
                return HomeCuratorResult(heroPool:[],shelves:[],live:live,usesSeed:false,onlyLive:!live.isEmpty)
            }
            let pool = Array(playable.prefix(12))
            return HomeCuratorResult(
                heroPool:pool,
                shelves:[Shelf(id:"user-library",title:"全部片库",items:playable)],
                live:live,usesSeed:false,onlyLive:false
            )
        }
        let laneMovies = home.shelves.flatMap(\.items)
        let pool = unique(home.hero_banners + laneMovies + fixtures)
        return HomeCuratorResult(
            heroPool:Array(pool.prefix(12)),
            shelves:home.shelves,
            live:live,usesSeed:true,onlyLive:false
        )
    }

    static func filter(_ movies: [Movie], genre: String) -> [Movie] {
        switch genre {
        case "全部": return movies
        case "电影": return movies.filter { $0.media_type == "movie" }
        case "剧集": return movies.filter { $0.media_type == "tv" }
        default: return movies.filter { $0.genres?.contains(where:{ $0.contains(genre) }) == true }
        }
    }
}
