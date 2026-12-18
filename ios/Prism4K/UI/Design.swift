import SwiftUI
import UIKit
import ImageIO

extension Color {
    init(rgb: Int) {
        self.init(.sRGB,red:Double((rgb >> 16) & 255)/255,green:Double((rgb >> 8) & 255)/255,blue:Double(rgb & 255)/255)
    }
}
enum Ink {
    static let black = Color(rgb:Tokens.black), pad = Color(rgb:Tokens.elevated)
    static let cyan = Color(rgb:Tokens.cyan), green = Color(rgb:Tokens.green), gold = Color(rgb:Tokens.gold)
    static let primary = Color.white.opacity(0.96), secondary = Color.white.opacity(0.64), dim = Color.white.opacity(0.38)
    static let dark = Color(rgb:0x0C101C).opacity(0.18), heavy = Color(rgb:0x101524).opacity(0.36)
    static let violet = Color(rgb:0xBF5AF2)
    static let gleam = LinearGradient(colors:[.white.opacity(0.16),.white.opacity(0.05),.white.opacity(0.11)],startPoint:.topLeading,endPoint:.bottomTrailing)
    static let rim = LinearGradient(colors:Tokens.edge.map { Color.white.opacity($0) },startPoint:.topLeading,endPoint:.bottomTrailing)
    static let prism = LinearGradient(colors:[Color(rgb:0x64D2FF).opacity(0.35),Color(rgb:0xBF5AF2).opacity(0.35),
                                              Color(rgb:0xFF375F).opacity(0.25)],startPoint:.leading,endPoint:.trailing)
    static let hero = Font.system(size:30,weight:.bold)
    static let section = Font.system(size:20,weight:.bold)
    static let card = Font.system(size:14,weight:.semibold)
    static let badge = Font.system(size:10,weight:.bold,design:.rounded)
    static let mono = Font.system(size:12,weight:.medium,design:.monospaced).monospacedDigit()
}
enum Motion: Int {
    case snappyPop, cinemaStage, liquidMorph, magneticTick, celebrate
    var animation: Animation {
        let p = Tokens.springs[rawValue]
        return .spring(response:p.0,dampingFraction:p.1)
    }
    static let pop = snappyPop.animation, stage = cinemaStage.animation, liquid = liquidMorph.animation
    static let tick = magneticTick.animation, success = celebrate.animation
    @MainActor func fire() {
        switch self {
        case .snappyPop: UIImpactFeedbackGenerator(style:.light).impactOccurred()
        case .cinemaStage: UIImpactFeedbackGenerator(style:.medium).impactOccurred()
        case .liquidMorph: UIImpactFeedbackGenerator(style:.soft).impactOccurred()
        case .magneticTick: UISelectionFeedbackGenerator().selectionChanged()
        case .celebrate: UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
    }
}

extension View {
    func glass<S: InsettableShape>(_ shape: S,heavy: Bool = false) -> some View {
        self.background {
            shape.fill(.ultraThinMaterial)
                .overlay(shape.fill(Ink.gleam))
                .overlay(shape.fill(heavy ? Ink.heavy : Ink.dark))
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Ink.rim,lineWidth:Tokens.highlight).allowsHitTesting(false))
    }
    func iridescent(_ r: CGFloat = 100) -> some View {
        overlay { CrystalRim(radius:r).allowsHitTesting(false) }
    }
    func pane(_ r: CGFloat = 24,heavy: Bool = false) -> some View { glass(RoundedRectangle(cornerRadius:r,style:.continuous),heavy:heavy) }
    func bubble() -> some View { glass(Capsule()) }
    func cta() -> some View {
        self.font(.system(size:16,weight:.bold)).foregroundStyle(Ink.black).frame(maxWidth:.infinity).frame(height:50)
            .background(.white,in:Capsule()).overlay(Capsule().strokeBorder(Ink.rim,lineWidth:0.5))
    }
    func iconButton(_ n: CGFloat = 38) -> some View { frame(width:n,height:n).bubble() }
    func rise(_ i: Int,_ step: Double = 0.035) -> some View { modifier(Rise(index:i,step:step)) }
    func shimmer() -> some View { overlay { Sweep().allowsHitTesting(false) }.clipShape(Capsule()) }
    func continuous(_ r: CGFloat) -> some View { clipShape(RoundedRectangle(cornerRadius:r,style:.continuous)) }
}
struct Rise: ViewModifier {
    let index: Int
    let step: Double
    @State private var raised = false
    func body(content: Content) -> some View {
        content.offset(y:raised ? 0:24).opacity(raised ? 1:0)
            .onAppear { withAnimation(Motion.stage.delay(Double(index)*step)) { raised = true } }
    }
}
struct Sweep: View {
    @State private var running = false
    var body: some View {
        GeometryReader { geo in
            Rectangle().fill(Ink.prism).frame(width:geo.size.width*0.65)
                .skewed().offset(x:geo.size.width*(running ? 1.2 : -1.2))
        }.onAppear { withAnimation(.linear(duration:1.4).repeatForever(autoreverses:false)) { running = true } }
    }
}
private extension View { func skewed() -> some View { rotationEffect(.degrees(12)).scaleEffect(y:2) } }
struct Pulse: View {
    @State private var on = false
    var body: some View {
        Circle().fill(Ink.green).frame(width:7,height:7).shadow(color:Ink.green,radius:on ? 8:2).opacity(on ? 1:0.55)
            .onAppear { withAnimation(.easeInOut(duration:1.1).repeatForever()) { on = true } }
    }
}
struct Tag: View {
    var title: String
    var color = Ink.cyan
    init(_ title: String,_ color: Color = Ink.cyan) { self.title = title; self.color = color }
    var body: some View {
        Text(title).font(Ink.badge).tracking(0.5).lineLimit(1).foregroundStyle(color)
            .padding(.horizontal,8).frame(height:20).bubble()
    }
}
struct Specs: View {
    let movie: Movie
    var body: some View {
        HStack(spacing:5) {

            if let s = movie.best_spec {
                if s.verified { Tag("4K") }
                if let hdr = s.hdr?.uppercased() {
                    if hdr.contains("DOLBY VISION") || hdr.contains("DV") { Tag("DV",Ink.gold) }
                    else if hdr.contains("HDR") { Tag("HDR",Ink.gold) }
                }
                if s.audio?.lowercased().contains("atmos") == true { Tag("Atmos",Ink.primary) }
                if s.has_zh_sub == true { Tag("中字",Ink.green) }
                if (s.fps ?? 0) >= 59 { Tag("60FPS") }
            }
        }
    }
}
struct DynamicPill: View {
    @EnvironmentObject var app: Cinema
    var body: some View {
        if let notice = app.pill {
            HStack(spacing:8) {
                if app.working { ProgressView().controlSize(.small) }
                else { Image(systemName:"sparkles").foregroundStyle(Ink.cyan) }
                Text(notice).lineLimit(1).minimumScaleFactor(0.7).font(Ink.card)
            }.padding(.horizontal,16).frame(height:36).bubble().shimmer().padding(.top,8)
                .transition(.scale(scale:0.3,anchor:.top).combined(with:.move(edge:.top)).combined(with:.opacity))
                .allowsHitTesting(false)
        }
    }
}

final class PaletteBox {
    let colors: [Color]
    init(_ colors: [Color]) { self.colors = colors }
}

final class ArtworkCache: @unchecked Sendable {
    static let shared = ArtworkCache()
    let images = NSCache<NSString,UIImage>()
    let palettes = NSCache<NSString,PaletteBox>()
    init() { images.totalCostLimit = 80*1024*1024; palettes.countLimit = 64 }

    /// Three-color palette for the fluid backdrop. Prefers curated seed
    /// palettes / TMDB aura colors, then samples the loaded poster in three
    /// weighted regions and finally falls back to a deterministic cinema hue.
    func palette(for movie: Movie) -> [Color] {
        let aura = movie.aura_colors?.joined(separator:",") ?? ""
        let poster = movie.poster_url ?? ""
        let backdrop = movie.backdrop_url ?? ""
        let rawKey = "palette:" + movie.id + "|" + poster + "|" + backdrop + "|" + aura
        let key = rawKey as NSString
        if let hit = palettes.object(forKey:key) { return hit.colors }
        var result = (movie.aura_colors ?? []).compactMap { hex -> Color? in
            let cleaned = hex.trimmingCharacters(in:CharacterSet(charactersIn:"#"))
            guard cleaned.count == 6, let value = Int(cleaned,radix:16) else { return nil }
            return Color(rgb:value)
        }
        if result.count < 3 {
            let links = [movie.poster_url,movie.backdrop_url].compactMap { $0 }
            for link in links {
                for suffix in ["small","wide"] {
                    if let image = images.object(forKey:(movie.id+link+suffix) as NSString) {
                        let sampled = ArtworkCache.palette(image)
                        if sampled.count >= 3 { result = sampled; break }
                    }
                }
                if result.count >= 3 { break }
            }
        }
        if result.count == 2 {
            result.append(result[0].opacity(0.75))
        }
        if result.isEmpty {
            let fallbacks: [[Int]] = [
                [0x2B4C7E,0x8B5CF6,0xD9A84E],[0x1F5E63,0x64D2FF,0xF4A261],
                [0x4A2F6B,0xE066A6,0xFFB86B],[0x274C3A,0x7FB069,0xE6C27A],
                [0x5B2A2A,0xE07A5F,0xF2CC8F],[0x25324A,0x7AA2E3,0xD9B26F]
            ]
            let hash = abs(movie.id.hashValue)
            let pick = fallbacks[hash % fallbacks.count]
            result = pick.map { Color(rgb:$0) }
        }
        palettes.setObject(PaletteBox(result),forKey:key)
        return result
    }

    static func palette(_ image: UIImage) -> [Color] {
        guard let cg = image.cgImage else { return [] }
        let w = 24, h = 24
        var pixels = [UInt8](repeating:0,count:w*h*4)
        pixels.withUnsafeMutableBytes { buf in
            let c = CGContext(data:buf.baseAddress,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                              space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)
            c?.draw(cg,in:CGRect(x:0,y:0,width:w,height:h))
        }
        var bins = [Int:Int]()
        for i in stride(from:0,to:pixels.count,by:4) {
            let r = Int(pixels[i]), g = Int(pixels[i+1]), b = Int(pixels[i+2])
            let weight = (max(r,g,b)-min(r,g,b)) + 8
            if max(r,g,b) < 28 { continue }
            let quant = ((r & 224)<<16) | ((g & 224)<<8) | (b & 224)
            bins[quant,default:0] += weight
        }
        var picks = [Int]()
        for item in bins.sorted(by:{ $0.value > $1.value }) {
            let rgb = item.key
            // Keep chromatic separation between the three palette entries.
            if picks.contains(where: { a in
                let dr = abs(((a >> 16) & 255)-((rgb >> 16) & 255))
                let dg = abs(((a >> 8) & 255)-((rgb >> 8) & 255))
                let db = abs((a & 255)-(rgb & 255))
                return dr+dg+db < 90
            }) { continue }
            picks.append(rgb)
            if picks.count == 3 { break }
        }
        while picks.count < 3 {
            let base = picks.first ?? 0x355C8C
            let shift = picks.count == 1 ? 0x384060 : 0x604030
            picks.append(base ^ shift)
        }
        return picks.map { Color(rgb:$0) }
    }
    // Decode just the initial stage and first visible rail from disk. Never
    // start a download here or do synchronous I/O in a scrolling View.body.
    func firstFrame(_ home: Home,cache: EngineCache) -> Home {
        prime(home,cache:cache)
        guard let first = home.hero_banners.first ?? home.shelves.first?.items.first else { return BuiltInSeedCatalog.home }
        let link = first.poster_url ?? first.backdrop_url ?? ""
        if BuiltInSeedCatalog.names.contains(link) || images.object(forKey:(first.id+link+"small") as NSString) != nil { return home }
        // Keep valid metadata, even if the image cache was evicted or corrupt.
        // Show an illustrated stage immediately, with cached rows still below.
        var result = home
        var seen = Set<String>()
        result.hero_banners = (BuiltInSeedCatalog.home.hero_banners + home.hero_banners).filter { seen.insert($0.id).inserted }
        result.shelves = BuiltInSeedCatalog.home.shelves + home.shelves.filter { !$0.id.hasPrefix("seed-") }
        return result
    }
    func prime(_ home: Home,cache: EngineCache) {
        func load(_ link: String?,key: String,limit: Int) {
            guard images.object(forKey:key as NSString) == nil, let link, let url = URL(string:link),
                  url.scheme == "https", (url.host == "image.tmdb.org" || PublicDiscovery.cover(url)), Endpoint.valid(url),
                  let data = cache.artwork(link) else { return }
            _ = try? decode(data,key,limit)
        }
        var seen = Set<String>()
        let films = (home.hero_banners + home.shelves.flatMap(\.items)).filter { seen.insert($0.id).inserted }
        guard let first = films.first else { return }
        let backdrop = first.backdrop_url ?? first.poster_url
        load(backdrop,key:first.id+(backdrop ?? "")+"wide",limit:1600)
        load(first.logo_url,key:first.logo_url ?? "",limit:660)
        let visible = Array(films.prefix(2)) + Array(films.suffix(1)) + Array((home.shelves.first?.items ?? []).prefix(4))
        for movie in visible {
            let link = movie.poster_url ?? movie.backdrop_url
            load(link,key:movie.id+(link ?? "")+"small",limit:1000)
        }
    }

    func fetch(_ url: URL,_ headers: [String:String],_ key: String,_ maxPixels: Int) async throws -> UIImage {
        if let i = images.object(forKey:key as NSString) { return i }
        guard ["https","http"].contains(url.scheme ?? ""), url.user == nil, url.password == nil else { throw PrismError.denied }
        var req = URLRequest(url:url)
        req.allHTTPHeaderFields = headers
        let cache = EngineCache()
        let path = "MetadataCache/Art/"+url.absoluteString.fingerprint
        let persist = headers.isEmpty && url.query == nil && (url.host == "image.tmdb.org" || PublicDiscovery.cover(url))
        if persist, let saved = cache.artwork(url.absoluteString), let pic = try? decode(saved,key,maxPixels) { return pic }
        let response = try await Transport().media(req,limit:12_582_912)
        guard response.code == 200 else { throw PrismError.denied }
        let bytes = response.data
        try Task.checkCancellation()
        let pic = try decode(bytes,key,maxPixels)
        if persist { try? cache.write(bytes,path) }
        return pic
    }

    func channel(_ url: URL,_ key: String) async throws -> UIImage {
        if let hit = images.object(forKey:key as NSString) { return hit }
        let bytes = try await SubscriptionHTTP().get(url,limit:2_097_152).data
        return try decode(bytes,key,600)
    }
    private func decode(_ bytes: Data,_ key: String,_ maxPixels: Int) throws -> UIImage {
        let config: [CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,
                                      kCGImageSourceShouldCacheImmediately:true,kCGImageSourceThumbnailMaxPixelSize:maxPixels]
        guard let source = CGImageSourceCreateWithData(bytes as CFData,nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source,0,config as CFDictionary) else { throw PrismError.empty }
        let image = UIImage(cgImage:cg)
        images.setObject(image,forKey:key as NSString,cost:cg.bytesPerRow*cg.height)
        return image
    }
    static func colors(_ image: UIImage) -> [Color] {
        guard let cg = image.cgImage else { return [] }
        var pixels = [UInt8](repeating:0,count:32*32*4)
        pixels.withUnsafeMutableBytes { buf in
            let c = CGContext(data:buf.baseAddress,width:32,height:32,bitsPerComponent:8,bytesPerRow:128,
                              space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)
            c?.draw(cg,in:CGRect(x:0,y:0,width:32,height:32))
        }
        var bins = [Int:Int]()
        for i in stride(from:0,to:pixels.count,by:4) {
            let r = Int(pixels[i]), g = Int(pixels[i+1]), b = Int(pixels[i+2])
            let weight = max(r,g,b)-min(r,g,b)
            if weight > 45 { bins[((r & 224)<<16) | ((g & 224)<<8) | (b & 224),default:0] += weight }
        }
        return bins.sorted { $0.value > $1.value }.prefix(2).map { Color(rgb:$0.key) }
    }
}
struct Artwork: View {
    @EnvironmentObject var app: Cinema
    var movie: Movie
    var wide = false
    var overrideURL: String?
    var aura = false
    var alignTop = false
    @State private var image: UIImage?
    @State private var colors = [Color]()
    private var link: String { overrideURL ?? (wide ? movie.backdrop_url : movie.poster_url) ?? movie.poster_url ?? movie.backdrop_url ?? "" }
    private var key: String { movie.id+link+(wide ? "wide":"small") }
    private var bundled: UIImage? {
        guard overrideURL == nil else { return nil }
        if BuiltInSeedCatalog.names.contains(link) { return UIImage(named:link+".jpg") }
        guard let name = BuiltInSeedCatalog.films.first(where:{ $0.tmdb_id == movie.tmdb_id && $0.media_type == movie.media_type })?.poster_url else { return nil }
        return UIImage(named:name+".jpg")
    }
    var body: some View {
        GeometryReader { geo in
            ZStack {
                Ink.pad
                if let image = ArtworkCache.shared.images.object(forKey:key as NSString) ?? image ?? bundled {
                    Image(uiImage:image).resizable().scaledToFill().frame(width:geo.size.width,height:geo.size.height,alignment:alignTop ? .top:.center).clipped()
                } else {
                    RadialGradient(colors:[Ink.cyan.opacity(0.18),Ink.pad],center:.topLeading,startRadius:0,endRadius:geo.size.height)
                    VStack(spacing:12) {
                        Image(systemName:"triangle").font(.system(size:30,weight:.thin))
                        Text(movie.title).font(Ink.card).multilineTextAlignment(.center).lineLimit(3)
                    }.foregroundStyle(Ink.secondary).padding(12)
                }
            }.frame(width:geo.size.width,height:geo.size.height).clipped()
            if aura {
                HStack(spacing:0) {
                    ForEach(0..<min(2,colors.count),id:\.self) { i in
                        RadialGradient(colors:[colors[i],.clear],center:.center,startRadius:2,endRadius:geo.size.width*0.6)
                    }
                }.frame(height:geo.size.height*0.8).offset(y:geo.size.height*0.52)
                    .blur(radius:Tokens.auraBlur).opacity(0.38).allowsHitTesting(false)
            }
        }
        .task(id:key) {
            image = nil
            colors = (movie.aura_colors ?? []).compactMap { Int($0.trimmingCharacters(in:CharacterSet(charactersIn:"#")),radix:16).map { Color(rgb:$0) } }
            if let video = app.libraryEntry(for:movie.id)?.subscription, let url = video.logo, link == url.absoluteString {
                guard let pic = try? await ArtworkCache.shared.channel(url,key), !Task.isCancelled else { return }
                image = pic
                return
            }
            guard let url = URL(string:link), Endpoint.valid(url) else { return }
            var headers = [String:String]()
            if let entry = app.libraryEntry(for:movie.id), link == entry.movie.poster_url,
               let c = app.connections.first(where:{ $0.id == entry.source }), c.kind != .tvbox,
               let origin = try? MediaServer.base(c.address,confirmed:c.confirmedHTTP == true), origin.sameServer(url) {
                headers = entry.artHeaders
            } else if url.scheme != "https" || !(url.host == "image.tmdb.org" || PublicDiscovery.cover(url)) { return }
            guard let pic = try? await ArtworkCache.shared.fetch(url,headers,key,wide ? 1600:1000), !Task.isCancelled else { return }
            image = pic
            if aura && colors.count < 2 { colors = ArtworkCache.colors(pic) }
        }
    }
}
struct Switcher: View {
    let choices: [String]
    @Binding var index: Int
    @Namespace private var ns
    var body: some View {
        HStack(spacing:2) {
            ForEach(choices.indices,id:\.self) { i in
                Button {
                    Motion.magneticTick.fire()
                    withAnimation(Motion.tick) { index = i }
                } label: {
                    Text(choices[i]).font(.system(size:12,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                        .frame(maxWidth:.infinity).frame(height:30)
                        .background { if i == index { Capsule().fill(.white.opacity(0.14)).matchedGeometryEffect(id:"selected",in:ns) } }
                }.accessibilityValue(i == index ? "已选":"未选")
            }
        }.padding(3).bubble()
    }
}
func clockText(_ n: Double) -> String {
    let value = Int(min(max(n.isFinite ? n:0,0),9999999))
    return String(format:"%02d:%02d:%02d",value/3600,(value/60)%60,value%60)
}

private struct CrystalRim: View {
    var radius: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        TimelineView(.animation(minimumInterval:1/24,paused:reduce)) { stamp in
            let angle = stamp.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy:6)*60
            RoundedRectangle(cornerRadius:radius,style:.continuous)
                .strokeBorder(AngularGradient(colors:[Ink.cyan,Ink.violet,Ink.gold,Ink.cyan],center:.center,angle:.degrees(angle)),lineWidth:1.1)
                .opacity(0.76).shadow(color:Ink.cyan.opacity(0.45),radius:6)
        }
    }
}

struct CrystalSlider: View {
    @Binding var value: Double
    let bounds: ClosedRange<Double>
    let step: Double
    init(value: Binding<Double>,in limits: ClosedRange<Double>,step: Double) {
        _value = value; bounds = limits; self.step = step
    }
    func apply(_ x: Double) { value = min(bounds.upperBound,max(bounds.lowerBound,(x/step).rounded()*step)) }
    var body: some View {
        GeometryReader { geo in
            let span = bounds.upperBound-bounds.lowerBound
            let fraction = max(0,min(1,(value-bounds.lowerBound)/span))
            ZStack(alignment:.leading) {
                RoundedRectangle(cornerRadius:14,style:.continuous).fill(Ink.gleam)
                RoundedRectangle(cornerRadius:14,style:.continuous)
                    .fill(LinearGradient(colors:[.white,Ink.cyan],startPoint:.leading,endPoint:.trailing))
                    .frame(width:geo.size.width*fraction).shadow(color:Ink.cyan,radius:6)
            }.pane(14).contentShape(Rectangle())
                .onTapGesture { p in apply(bounds.lowerBound + span * Double(p.x/max(geo.size.width,1))) }
                .simultaneousGesture(DragGesture(minimumDistance:9).onChanged { drag in
                    guard abs(drag.translation.width) > abs(drag.translation.height) else { return }
                    apply(bounds.lowerBound + span * Double(drag.location.x/max(geo.size.width,1)))
                })
        }.frame(height:30).accessibilityElement().accessibilityValue(String(format:"%.2f",value))
            .accessibilityAdjustableAction { apply(value + ($0 == .increment ? step:-step)) }
    }
}
struct CrystalToggle: View {
    let label: String
    @Binding var on: Bool
    let compact: Bool
    init(_ label: String,isOn: Binding<Bool>,compact: Bool = false) { self.label = label; _on = isOn; self.compact = compact }
    var body: some View {
        Button {
            Motion.magneticTick.fire()
            withAnimation(Motion.pop) { on.toggle() }
        } label: {
            HStack {
                Text(label).font(Ink.card).multilineTextAlignment(.leading)
                Spacer()
                Capsule().fill(LinearGradient(colors:on ? [Ink.cyan,Ink.gold]:[.white.opacity(0.22),.white.opacity(0.14)],startPoint:.leading,endPoint:.trailing))
                    .frame(width:42,height:24)
                    .overlay { Circle().fill(.white).padding(2.5).shadow(radius:2,y:1).offset(x:on ? 9:-9) }
                    .shadow(color:on ? Ink.cyan.opacity(0.46):.clear,radius:7)
            }.padding(11).contentShape(Rectangle())
                .background {
                    if !compact { Color.clear.background(on ? Ink.cyan.opacity(0.10):.clear).pane(16) }
                }
        }.buttonStyle(.plain).accessibilityValue(on ? "开启":"关闭")
    }
}

struct TitleLogo: View {
    let movie: Movie
    @State private var logo: UIImage?
    var body: some View {
        Group {
            if let logo = ArtworkCache.shared.images.object(forKey:(movie.logo_url ?? "") as NSString) ?? logo { Image(uiImage:logo).resizable().scaledToFit().frame(maxWidth:236,maxHeight:66) }
            else { Text(movie.title).font(Ink.hero).lineLimit(2).minimumScaleFactor(0.65) }
        }.shadow(radius:10).task(id:movie.logo_url) {
            logo = nil
            guard let raw = movie.logo_url,let url = URL(string:raw),Endpoint.valid(url),url.scheme == "https",url.host == "image.tmdb.org" else { return }
            let result = try? await ArtworkCache.shared.fetch(url,[:],raw,660)
            if !Task.isCancelled { logo = result }
        }
    }
}
