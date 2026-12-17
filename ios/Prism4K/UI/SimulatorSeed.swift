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

// Inspect the actual compressed sample packets. No synthetic dashboard series
// and no assumptions about hardware decoding on the iOS simulator.
struct SampleMeasurements {
    let video, audio, color: String
    let rates: [Double]
    private static func codec(_ format: CMFormatDescription) -> String {
        let code = CMFormatDescriptionGetMediaSubType(format)
        let bytes = [24,16,8,0].map { UInt8(truncatingIfNeeded:code >> $0) }
        return String(bytes:bytes,encoding:.ascii) ?? "—"
    }
    static func read(_ asset: AVAsset) async -> Self? {
        do {
            guard let track = try await asset.loadTracks(withMediaType:.video).first,
                  let format = try await track.load(.formatDescriptions).first else { return nil }
            var audio = "—"
            if let sound = try await asset.loadTracks(withMediaType:.audio).first,
               let desc = try await sound.load(.formatDescriptions).first { audio = codec(desc) }
            let primaries = CMFormatDescriptionGetExtension(format,extensionKey:kCMFormatDescriptionExtension_ColorPrimaries) as? String
            let reader = try AVAssetReader(asset:asset)
            let output = AVAssetReaderTrackOutput(track:track,outputSettings:nil)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { return nil }
            reader.add(output)
            guard reader.startReading() else { return nil }
            var rates = [Double]()
            while let packet = output.copyNextSampleBuffer() {
                if Task.isCancelled { reader.cancelReading(); return nil }
                let t = CMSampleBufferGetPresentationTimeStamp(packet).seconds
                guard t.isFinite, (0..<120).contains(t) else { continue }
                let i = Int(t)
                while rates.count <= i { rates.append(0) }
                rates[i] += Double(CMSampleBufferGetTotalSampleSize(packet))*8/1e6
            }
            guard reader.status == .completed else { return nil }
            return Self(video:codec(format),audio:audio,color:primaries ?? "未标注",rates:rates)
        } catch { return nil }
    }
}

extension Cinema {
    func seedForSnapshots() {
        offline = true
        let entries: [(Int,String,Int,String)] = [
            (157336,"星际穿越",2014,"gEU2QniE6E77NI6lCU6MxlNBvIx"),
            (693134,"沙丘 2",2024,"8b8R8l88Qje9dn9OE8PY05Nxl1X"),
            (335984,"银翼杀手 2049",2017,"gajva2L0rPYkEWjzgFlBXCAVBE5")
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
            m.poster_url = art(image,size:"w780")
            return m
        }
        films[0].backdrop_url = art("rAiYTfKGqDCRIIqo664sY9XZIvQ",size:"w1280")
        films[0].genres = ["科幻","冒险"]
        films[0].overview = "在地球逐渐失去生机的未来，库珀和同伴穿过土星附近的虫洞，寻找人类可以生存的新家园。"
        films[0].recommendations = Array(films.dropFirst())
        films[0].cast = [
            ActorCredit(name:"克里斯托弗·诺兰",profile_url:art("xuAIuYSmsUzKlUMBFGVZaWsY3DZ",size:"w342"),character:"导演"),
            ActorCredit(name:"马修·麦康纳",profile_url:art("lCySuYjhXix3FzQdS4oceDDrXKI",size:"w342"),character:"库珀"),
            ActorCredit(name:"安妮·海瑟薇",profile_url:art("dUnrbrn2FeqfdpGRArPZeWPsS2g",size:"w342"),character:"布兰德")
        ]
        home = Home(hero_banners:films,shelves:[Shelf(id:"review",title:"高分经典",items:films)])
        for movie in films.prefix(2) {
            history[Selection(movie:movie).id] = History(time:movie.tmdb_id == 157336 ? 3480:1234,total:8400)
        }
        // The real collection UI also displays saved, non-playable metadata.
        // Never create a library stream or a playback counter for those cards.
        let selection = BuiltInSeedCatalog.films.filter { $0.id != films[0].id }
        favorites = Set((films + Array(selection.prefix(6))).map(\.id))
        watched = Set(films.prefix(2).map(\.id))
        guard let url = Bundle.main.url(forResource:"sim-clip",withExtension:"mp4") else { return }
        var clip = Movie(tmdb_id:0,media_type:"movie",title:"Sintel · 本地演示")
        clip.localID = "snapshot-sintel"
        clip.year = 2010
        clip.poster_url = art("l98Zns4oQe1BSvbF4hJ8oL6VSf0",size:"w780")
        clip.backdrop_url = clip.poster_url
        clip.overview = "Blender Foundation · Sintel 官方预告片。弹幕为本地演示。"
        library[clip.id] = LibraryEntry(movie:clip,source:"test",input:.fixture(url),artHeaders:[:])
    }
}
#endif
