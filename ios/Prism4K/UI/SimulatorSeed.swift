#if DEBUG && targetEnvironment(simulator)
import SwiftUI
import AVFoundation

struct SampleSurface: UIViewRepresentable {
    let source: AVPlayer
    final class Output: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
    }
    func makeUIView(context: Context) -> Output {
        let view = Output()
        let layer = view.layer as? AVPlayerLayer
        layer?.player = source
        layer?.videoGravity = .resizeAspectFill
        return view
    }
    func updateUIView(_ uiView: Output,context: Context) {}
}

extension Cinema {
    func seedForSnapshots() {
        offline = true
        let entries: [(Int,String,Int,String)] = [
            (157336,"星际穿越",2014,"gEU2QniE6E77NI6lCU6MxlNBvIx"),
            (693134,"沙丘 2",2024,"8b8R8l88Qje9dn9OE8PY05Nxl1X"),
            (335984,"银翼杀手 2049",2017,"ilRyazdMJwN05exqhwK4tMKBYZs")
        ]
        func art(_ name: String,size: String) -> String {
            let url = "https://image.tmdb.org/t/p/\(size)/\(name).jpg"
            if let file = Bundle.main.url(forResource:"sim-"+name,withExtension:"jpg"),let data = try? Data(contentsOf:file) {
                try? EngineCache().write(data,"MetadataCache/Art/"+url.fingerprint)
            }
            return url
        }
        var films = entries.map { id,title,year,image -> Movie in
            var m = Movie(tmdb_id:id,media_type:"movie",title:title)
            m.year = year
            m.poster_url = art(image,size:id == 335984 ? "w1280":"w780")
            return m
        }
        films[0].backdrop_url = art("rAiYTfKGqDCRIIqo664sY9XZIvQ",size:"w1280")
        films[0].genres = ["科幻","冒险"]
        films[0].overview = "在地球逐渐失去生机的未来，库珀和同伴穿过土星附近的虫洞，寻找人类可以生存的新家园。"
        films[0].recommendations = Array(films.dropFirst())
        films[0].cast = [ActorCredit(name:"克里斯托弗·诺兰",character:"导演"),ActorCredit(name:"马修·麦康纳",character:"库珀"),ActorCredit(name:"安妮·海瑟薇",character:"布兰德")]
        home = Home(hero_banners:films,shelves:[Shelf(id:"review",title:"高分精选",items:films)])
        for movie in films.prefix(2) {
            history[Selection(movie:movie).id] = History(time:movie.tmdb_id == 157336 ? 3480:1234,total:8400)
        }
        guard let url = Bundle.main.url(forResource:"sim-clip",withExtension:"mp4") else { return }
        var clip = Movie(tmdb_id:0,media_type:"movie",title:"Sintel · 本地演示")
        clip.localID = "snapshot-sintel"
        clip.year = 2010
        clip.poster_url = "https://media.w3.org/2010/05/sintel/poster.png"
        clip.backdrop_url = clip.poster_url
        clip.overview = "Blender Foundation · Sintel 官方预告片。弹幕为本地演示。"
        library[clip.id] = LibraryEntry(movie:clip,source:"test",input:.fixture(url),artHeaders:[:])
    }
}
#endif
