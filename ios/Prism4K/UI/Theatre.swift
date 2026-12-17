import SwiftUI
import CoreMotion

struct Theatre: View {
    @EnvironmentObject private var app: Cinema
    @Namespace private var portal
    var body: some View {
        ZStack(alignment:.top) {
            Ink.black.ignoresSafeArea()
            RadialGradient(colors:[Color(rgb:0x193456),.clear],center:.topLeading,startRadius:0,endRadius:500).ignoresSafeArea()
            RadialGradient(colors:[Ink.violet.opacity(0.18),.clear],center:.bottomTrailing,startRadius:0,endRadius:380).ignoresSafeArea()
            ZStack {
                ZStack(alignment:.bottom) {
                    switch app.tab {
                    case 1: Garage(portal:portal)
                    case 2: Finder(portal:portal)
                    case 3: Profile(portal:portal)
                    default: HomeScreen(portal:portal)
                    }
                    if app.expanded == nil && app.detail == nil {
                        GeometryReader { geo in
                            VStack(spacing:0) {
                                Spacer(minLength:0)
                                LinearGradient(colors:[.clear,Ink.black.opacity(0.94)],startPoint:.top,endPoint:.bottom)
                                    .frame(height:88)
                                Ink.black.opacity(0.94).frame(height:geo.safeAreaInsets.bottom)
                            }.frame(width:geo.size.width,height:geo.size.height+geo.safeAreaInsets.bottom)
                        }.allowsHitTesting(false).accessibilityHidden(true)
                        GravityCore()
                    }
                }
                if let shelf = app.expanded { AllMovies(shelf:shelf,portal:portal).transition(.move(edge:.trailing)) }
                if let focus = app.detail { Detail(focus:focus,portal:portal).id(focus.key).transition(.opacity) }
            }
            .blur(radius:app.preview == nil ? 0:18)
            .allowsHitTesting(app.preview == nil && !app.binding && !app.adding && !app.sourceGuide && app.playing == nil)
            if let focus = app.preview { Peek(focus:focus,portal:portal) }
            if app.sourceGuide { SourceGuide().transition(.opacity) }
            if app.adding { AddSource() }
            if app.binding { BindCard() }
            if let selection = app.playing {
                PlayerScreen(item:selection,store:app).id(selection.id)
                    .transition(.scale(scale:0.88).combined(with:.opacity)).background(Ink.black.ignoresSafeArea())
            }
            DynamicPill().zIndex(9)
        }.frame(maxWidth:.infinity,maxHeight:.infinity).statusBarHidden(app.playing != nil)
        .onChange(of:app.playing != nil) { _,active in Orientation.movie(active) }
    }
}

private struct SourceGuide: View {
    @EnvironmentObject var app: Cinema
    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial).ignoresSafeArea()
                .onTapGesture { app.sourceGuide = false }
            VStack(spacing:16) {
                HStack {
                    Text("选择播放来源").font(Ink.section)
                    Spacer()
                    Button { app.sourceGuide = false } label: { Image(systemName:"xmark").iconButton() }
                        .accessibilityLabel("取消").accessibilityIdentifier("guideClose")
                }
                Text("目前只有影片资料。可以添加自己的片源，或连接影片服务。")
                    .font(Ink.card).foregroundStyle(Ink.secondary)
                Button { app.chooseSource(service:false) } label: {
                    Label("去片库添加来源",systemImage:"plus").cta()
                }.accessibilityIdentifier("guideLibrary")
                Button { app.chooseSource(service:true) } label: {
                    Label("去我的连接影片服务",systemImage:"network")
                        .font(Ink.card).frame(maxWidth:.infinity,minHeight:46).bubble()
                }.accessibilityIdentifier("guideService")
            }.padding(20).pane(28,heavy:true).iridescent(28).padding(24)
        }.accessibilityAddTraits(.isModal)
    }
}

private struct GravityCore: View {
    @EnvironmentObject var app: Cinema
    @State private var open = false
    @State private var chosen: Int?
    @State private var moved = false
    @State private var pulse = false
    private let icons = ["house.fill","square.grid.2x2.fill","magnifyingglass","person.fill"]
    private let spring = Animation.spring(response:0.42,dampingFraction:0.72)
    func go(_ i: Int?) {
        withAnimation(spring) {
            open = false
            chosen = nil
            if let i { app.tab = i }
        }
        Motion.magneticTick.fire()
    }
    var body: some View {
        ZStack(alignment:.bottom) {
            if open {
                Color.clear.contentShape(Rectangle()).ignoresSafeArea()
                    .onTapGesture { go(nil) }.transition(.opacity)
                LinearGradient(stops:NavigationOrbit.shadeStops.map {
                    .init(color:$0.1 == 0 ? .clear : Ink.black.opacity($0.1),
                          location:$0.0/NavigationOrbit.shadeHeight)
                },startPoint:.bottom,endPoint:.top)
                    .frame(height:NavigationOrbit.shadeHeight)
                    .frame(maxHeight:.infinity,alignment:.bottom).ignoresSafeArea(edges:.bottom)
                    .allowsHitTesting(false).accessibilityHidden(true).transition(.opacity)
            }
            ZStack {
                Circle().trim(from:0.56,to:0.94).stroke(Ink.rim,lineWidth:1.2)
                    .frame(width:252,height:252).shadow(color:Ink.cyan,radius:6)
                    .scaleEffect(open ? 1:0.18).opacity(open ? 1:0).allowsHitTesting(false)
                ForEach(open ? 0..<4:0..<0,id:\.self) { i in
                    let p = NavigationOrbit.stars[i]
                    Button { go(i) } label: {
                        Image(systemName:icons[i]).font(.system(size:20)).iconButton(52)
                            .foregroundStyle(chosen == i ? Ink.cyan:Ink.primary)
                            .overlay(alignment:.bottom) {
                                // The rail captions now stay sharp behind the
                                // orbit. Separate only the four tiny labels.
                                Text(NavigationOrbit.titles[i]).font(.caption2.bold()).fixedSize()
                                    .padding(.horizontal,7).padding(.vertical,3)
                                    .background(Ink.black.opacity(0.86),in:Capsule())
                                    .shadow(radius:4).offset(y:23)
                            }
                    }.shadow(color:Ink.cyan.opacity(chosen == i ? 0.95:0.2),radius:12)
                        .scaleEffect(chosen == i ? 1.13:1)
                        .offset(x:CGFloat(p.0),y:CGFloat(p.1))
                        .transition(.offset(x:-CGFloat(p.0),y:-CGFloat(p.1))
                            .combined(with:.scale(scale:0.2)).combined(with:.opacity)
                            .animation(spring.delay(Double(i)*0.04)))
                        .accessibilityLabel(NavigationOrbit.titles[i]).accessibilityIdentifier("star\(i)")
                }
                ZStack {
                    Image(systemName:icons[app.tab]).opacity(open ? 0:1).scaleEffect(open ? 0.74:1)
                    Image(systemName:"xmark").opacity(open ? 1:0).scaleEffect(open ? 1:0.72)
                        .rotationEffect(.degrees(open ? 0:-18))
                }.font(.system(size:21,weight:.semibold))
                    .frame(width:58,height:58).bubble().iridescent()
                    .shadow(color:Ink.cyan.opacity(pulse ? 0.46:0.25),radius:pulse ? 19:9)
                    .contentShape(Circle())
                    .gesture(DragGesture(minimumDistance:0,coordinateSpace:.global).onChanged { drag in
                        let d = drag.translation
                        if hypot(d.width,d.height) > 16 {
                            moved = true
                            withAnimation(spring) { open = true }
                        }
                        let next = NavigationOrbit.direction(x:d.width,y:d.height)
                        if next != chosen { Motion.magneticTick.fire(); chosen = next }
                    }.onEnded { _ in
                        if moved { go(chosen) } else { withAnimation(spring) { open.toggle() } }
                        moved = false
                    })
                    .accessibilityElement().accessibilityLabel(open ? "收起导航":"导航").accessibilityIdentifier("orbit")
                    .accessibilityAddTraits(.isButton).accessibilityAction { withAnimation(spring) { open.toggle() } }
                    .onAppear { withAnimation(.easeInOut(duration:2.4).repeatForever()) { pulse = true } }
            }.frame(width:58,height:58).padding(.bottom,8)
        }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.bottom)
    }
}

private extension View {
    @ViewBuilder func posterSource(_ key: String,_ namespace: Namespace.ID,hidden: Bool) -> some View {
        // During presentation the expanded image is the only geometry source.
        // Keep the original tile's layout without pinning the destination to 116×174.
        if hidden { self.hidden() }
        else { self.matchedGeometryEffect(id:key,in:namespace) }
    }
}

struct Tile: View {
    @EnvironmentObject var app: Cinema
    let movie: Movie
    let portal: Namespace.ID
    let key: String
    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            Artwork(movie:movie).frame(width:114,height:168).continuous(20)
                .posterSource(key,portal,hidden:app.preview?.key == key || app.detail?.key == key)
                .overlay(alignment:.bottomTrailing) {
                    if movie.localID != nil { Tag(app.isSubscription(movie) ? "TVBox":"私库",Ink.green).padding(7) }
                    else if let s = movie.best_spec, s.verified {
                        Tag((s.hdr?.contains("Dolby") == true || s.hdr?.contains("DV") == true) ? "4K DV":"4K").padding(7)
                    }
                }
            Text(movie.title).font(Ink.card).lineLimit(1).frame(width:114,height:18,alignment:.leading)
        }.contentShape(Rectangle())
            .gesture(LongPressGesture(minimumDuration:0.28).exclusively(before:TapGesture()).onEnded { result in
                switch result {
                case .first: app.show(movie,key,hold:true)
                case .second: app.show(movie,key)
                }
            })
            .accessibilityElement(children:.combine).accessibilityAddTraits(.isButton).accessibilityIdentifier(key)
            .accessibilityAction { app.show(movie,key) }
    }
}
struct Rail: View {
    @EnvironmentObject var app: Cinema
    let shelf: Shelf
    let portal: Namespace.ID
    var body: some View {
        if !shelf.items.isEmpty {
            VStack(alignment:.leading,spacing:12) {
                HStack {
                    Text(shelf.title).font(Ink.section).frame(minHeight:24)
                    Spacer()
                    Button("全部  ›") { withAnimation(Motion.stage) { app.expanded = shelf } }
                        .font(Ink.card).foregroundStyle(Ink.secondary)
                }.padding(.horizontal,20)
                ScrollView(.horizontal) {
                    LazyHStack(spacing:12) {
                        ForEach(shelf.items) { m in
                            Tile(movie:m,portal:portal,key:shelf.id+m.id)
                        }
                    }.padding(.horizontal,20)
                }.scrollIndicators(.hidden)
            }
        }
    }
}
private struct AllMovies: View {
    @EnvironmentObject var app: Cinema
    let shelf: Shelf
    let portal: Namespace.ID
    var body: some View {
        ScrollView {
            HStack {
                Text(shelf.title).font(Ink.section)
                Spacer()
                Button { withAnimation(Motion.stage) { app.expanded = nil } } label: { Image(systemName:"xmark").iconButton() }
            }.padding(20)
            LazyVGrid(columns:[GridItem(.adaptive(minimum:116),spacing:12)],spacing:16) {
                ForEach(shelf.items) { m in Tile(movie:m,portal:portal,key:"wall"+m.id) }
            }.padding(.horizontal,20)
        }.background(Ink.black.ignoresSafeArea())
    }
}
private final class Tilt: ObservableObject {
    private let motion = CMMotionManager()
    @Published var vector = CGSize.zero
    func start() {
        guard motion.isDeviceMotionAvailable else { return }
        motion.deviceMotionUpdateInterval = 1/30
        var pitch: Double?
        motion.startDeviceMotionUpdates(to:.main) { [weak self] sample,_ in
            guard let a = sample?.attitude else { return }
            if pitch == nil { pitch = a.pitch }
            self?.vector = CGSize(width:max(-1,min(1,a.roll*2)),height:max(-1,min(1,(a.pitch-(pitch ?? 0))*2)))
        }
    }
    func stop() { motion.stopDeviceMotionUpdates() }
}
private struct HomeScreen: View {
    @EnvironmentObject var app: Cinema
    let portal: Namespace.ID
    @State private var selection: String?
    @State private var spin = 0.0
    @State private var rich: Movie?
    @State private var drift = false
    @State private var stage = HomeStage(scrollOffset:0)
    @GestureState private var delta = CGSize.zero
    private var heroes: [Movie] {
        var seen = Set<String>()
        return (app.home.hero_banners + app.wall + app.home.shelves.flatMap(\.items)).filter { seen.insert($0.id).inserted }
    }
    private func random() {
        let movies = heroes
        let pool = movies.filter { $0.id != (selection ?? movies.first?.id) }
        let top = pool.filter { ($0.rating ?? 0) >= 7.5 }
        guard let pick = top.randomElement() ?? pool.randomElement() else { app.notice("暂无其他影片"); return }
        Motion.snappyPop.fire()
        withAnimation(.easeInOut(duration:0.52)) { spin += 360 }
        Task { try? await Task.sleep(for:.milliseconds(180)); selection = pick.id }
    }
    private func featured(_ movie: Movie) -> Movie {
        guard let rich, rich.id == movie.id else { return movie }
        var result = movie
        result.logo_url = movie.logo_url ?? rich.logo_url
        result.genres = movie.genres?.isEmpty == false ? movie.genres : rich.genres
        result.poster_url = movie.poster_url ?? rich.poster_url
        result.backdrop_url = movie.backdrop_url ?? rich.backdrop_url
        result.seasons = movie.seasons ?? rich.seasons
        return result
    }
    var body: some View {
        GeometryReader { geo in
            let films = heroes
            let page = films.firstIndex { $0.id == selection } ?? 0
            let current = films.indices.contains(page) ? featured(films[page]) : nil
            let width = geo.size.width
            let height = min(400,max(375,width*1.02))
            ZStack(alignment:.top) {
                if let current {
                    Artwork(movie:current,wide:true).id(current.id)
                        .scaleEffect(drift ? 1.4:1.18).offset(x:drift ? 16:-16)
                        .saturation(1.6).blur(radius:62).opacity(0.55).ignoresSafeArea()
                        .animation(.easeInOut(duration:0.7),value:current.id).allowsHitTesting(false)
                    LinearGradient(colors:[.clear,Ink.black.opacity(0.18),Ink.black],startPoint:.top,endPoint:.bottom)
                        .ignoresSafeArea().allowsHitTesting(false)
                    // Physically outside ScrollView. The three cards share one
                    // projection; no compensating offset or pinned scroll cell.
                    Hero(films:films,movie:current,page:page,spin:spin,width:width,height:height,delta:delta)
                        .rotation3DEffect(.degrees(stage.degrees),axis:(x:1,y:0,z:0),anchor:.top,perspective:0.55)
                        .scaleEffect(stage.scale,anchor:.top)
                        .blur(radius:stage.blur).opacity(stage.opacity)
                        .padding(.top,56).allowsHitTesting(false).accessibilityHidden(true)
                }
                ScrollViewReader { reader in
                    VStack(spacing:0) {
                        header(current,reader,width)
                        ScrollView {
                            VStack(spacing:0) {
                                GeometryReader { probe in
                                    let y = probe.frame(in:.named("feed")).minY
                                    Color.clear.onChange(of:y) { _,value in stage = HomeStage(scrollOffset:-value) }
                                }.frame(height:1).id("stageTop")
                                if let current {
                                    interaction(current,films,page,width).frame(height:height-1)
                                    actions(current).padding(.top,14)
                                        .opacity(max(0,1-stage.fold*2)).allowsHitTesting(stage.fold < 0.45)
                                        .accessibilityHidden(stage.fold >= 0.45)
                                } else { empty.frame(height:390) }
                                rails.padding(.top,24)
                            }
                        }.coordinateSpace(name:"feed").scrollIndicators(.hidden)
                            .refreshable { await app.refresh() }
                    }
                }
            }.task(id:current?.id) {
                rich = nil
                guard let current, current.localID == nil, current.logo_url == nil else { return }
                let result = try? await app.scraper.detail(current)
                if !Task.isCancelled { rich = result }
            }.onAppear { withAnimation(.easeInOut(duration:8).repeatForever()) { drift = true } }
        }
    }

    private func header(_ current: Movie?,_ reader: ScrollViewProxy,_ width: CGFloat) -> some View {
        ZStack {
            HStack {
                Text("Prism").font(.system(size:23,weight:.heavy,design:.rounded)).tracking(1.2)
                    .foregroundStyle(LinearGradient(colors:[.white,Ink.cyan,Color(rgb:0xD896FF)],startPoint:.leading,endPoint:.trailing))
                    .accessibilityIdentifier("wordmark")
                Spacer()
                Button(action:random) { Image(systemName:"die.face.5").iconButton(34) }
                    .accessibilityLabel("随机一部").accessibilityIdentifier("dice")
            }.padding(.horizontal,22)
            if stage.miniature, let current {
                HStack(spacing:0) {
                    Button {
                        withAnimation(.easeInOut(duration:0.48)) { reader.scrollTo("stageTop",anchor:.top) }
                    } label: {
                        HStack(spacing:7) {
                            Artwork(movie:current).frame(width:24,height:34).continuous(7)
                            Text(current.title).font(.system(size:13,weight:.semibold)).lineLimit(1)
                        }.padding(.leading,8).frame(maxWidth:.infinity,minHeight:44,alignment:.leading).contentShape(Rectangle())
                    }.accessibilityLabel(current.title).accessibilityIdentifier("miniReturn")
                    Button { app.play(current) } label: {
                        Image(systemName:"play.fill").font(.system(size:12,weight:.bold))
                            .foregroundStyle(Ink.black).frame(width:28,height:28).background(.white,in:Circle())
                            .frame(width:44,height:44).contentShape(Rectangle())
                    }.accessibilityLabel("播放"+current.title).accessibilityIdentifier("miniPlay")
                }.frame(width:HomeStage.capsuleWidth(width)).bubble().iridescent()
                    .transition(.scale(scale:0.76,anchor:.top).combined(with:.opacity))
            }
        }.frame(height:56).animation(.spring(response:0.42,dampingFraction:0.78),value:stage.miniature)
    }

    // The scroll view owns the entire vertical pan, including the transparent
    // stage opening. Only horizontal movement feeds the hero's touch parallax.
    private func interaction(_ movie: Movie,_ films: [Movie],_ page: Int,_ width: CGFloat) -> some View {
        func step(_ direction: Int) {
            guard films.count > 1 else { return }
            withAnimation(Motion.stage) { selection = films[(page+films.count+direction)%films.count].id }
        }
        return Color.clear.contentShape(Rectangle())
            .onTapGesture { p in
                if abs(p.x-width/2) > width*Tokens.heroRatio/2 { step(p.x < width/2 ? -1:1) }
                else { app.show(movie,"hero"+movie.id) }
            }
            .onLongPressGesture(minimumDuration:0.32) { app.show(movie,"hero"+movie.id,hold:true) }
            .simultaneousGesture(DragGesture(minimumDistance:16,coordinateSpace:.global).updating($delta) { v,s,_ in
                if abs(v.translation.width) > abs(v.translation.height) { s = v.translation }
            }.onEnded { v in
                let d = v.translation
                if abs(d.width) > 40 && abs(d.width) > abs(d.height) { step(d.width < 0 ? 1:-1) }
            })
            .allowsHitTesting(!stage.miniature).accessibilityHidden(stage.miniature)
            .accessibilityElement().accessibilityLabel(movie.title).accessibilityIdentifier("heroTouch")
            .accessibilityAddTraits(.isButton).accessibilityAction { app.show(movie,"hero"+movie.id) }
    }
    private func actions(_ movie: Movie) -> some View {
        HStack(spacing:10) {
            Button { app.play(movie) } label: { Label(playText(movie),systemImage:"play.fill").cta() }
                .accessibilityIdentifier("play")
            Button { app.show(movie,"hero"+movie.id) } label: { Image(systemName:"info").iconButton(48) }
                .accessibilityIdentifier("details").accessibilityLabel("详情")
        }.padding(.horizontal,24)
    }
    private var rails: some View {
        VStack(spacing:24) {
            ContinueRail(portal:portal)
            if !app.wall.isEmpty { Rail(shelf:Shelf(id:"personal",title:"我的片库",items:app.wall),portal:portal) }
            ForEach(app.home.shelves) { shelf in Rail(shelf:shelf,portal:portal) }
        }.padding(.bottom,144).frame(maxWidth:.infinity)
            .background {
                VStack(spacing:0) {
                    LinearGradient(colors:[.clear,Ink.black.opacity(0.53),Ink.black.opacity(0.95)],startPoint:.top,endPoint:.bottom)
                        .frame(height:110)
                    Ink.black.opacity(0.95)
                }.padding(.top,-110).opacity(stage.fold).allowsHitTesting(false)
            }
    }
    func playText(_ movie: Movie) -> String {
        guard let item = app.resume(movie),let record = app.history[item.id] else { return "播放" }
        return "继续播放 · "+clockText(record.time)
    }
    private var empty: some View {
        VStack(spacing:18) {
            Image(systemName:"triangle").font(.system(size:84,weight:.ultraLight)).foregroundStyle(Ink.prism)
            if app.loading { ProgressView() }
            else {
                Text("从你的片库开始").font(Ink.section)
                Button("添加来源") { app.adding = true }.padding().bubble()
                Button("重新载入") { Task { await app.refresh() } }.font(Ink.card).foregroundStyle(Ink.cyan)
            }
        }
    }
}

private struct Hero: View {
    @EnvironmentObject var app: Cinema
    @Environment(\.accessibilityReduceMotion) private var reduce
    let films: [Movie]
    let movie: Movie
    let page: Int
    let spin: Double
    let width: CGFloat
    let height: CGFloat
    let delta: CGSize
    @StateObject private var tilt = Tilt()
    private var x: CGFloat { min(1,max(-1,tilt.vector.width + delta.width/125)) }
    private var y: CGFloat { min(1,max(-1,tilt.vector.height + delta.height/180)) }
    var body: some View {
        ZStack {
            if films.count > 1 {
                ForEach([-1,1],id:\.self) { d in
                    let neighbor = films[(page+films.count+d)%films.count]
                    Artwork(movie:neighbor).frame(width:width*0.48,height:height*0.80)
                        .continuous(26).rotation3DEffect(.degrees(Double(d)*(-26)),axis:(x:0,y:1,z:0))
                        .blur(radius:1.35).opacity(0.58).offset(x:CGFloat(d)*width*0.64+delta.width*0.12)
                }
            }
            card.rotation3DEffect(.degrees(Double(x)*10+spin),axis:(x:0,y:1,z:0),perspective:0.52)
                .rotation3DEffect(.degrees(Double(y)*(-7)),axis:(x:1,y:0,z:0),perspective:0.5)
                .offset(x:delta.width*0.25)
        }.frame(width:width,height:height)
            .onAppear { if !reduce { tilt.start() } }.onDisappear { tilt.stop() }
    }
    private var card: some View {
        ZStack(alignment:.bottomLeading) {
            Artwork(movie:movie,wide:true).scaleEffect(1.12).offset(x:-x*14,y:-y*12)
            Artwork(movie:movie,alignTop:true).scaleEffect(1.06,anchor:.top).offset(x:x*8,y:y*5-5)
                .mask(LinearGradient(colors:[.white,.white,.white.opacity(0.75)],startPoint:.top,endPoint:.bottom))
            LinearGradient(colors:[.clear,Ink.black.opacity(0.8)],startPoint:.center,endPoint:.bottom)
            VStack(alignment:.leading,spacing:8) {
                Specs(movie:movie)
                TitleLogo(movie:movie)
                if !movie.subtitle.isEmpty { Text(movie.subtitle).lineLimit(1).font(.caption.bold()).foregroundStyle(.white.opacity(0.82)) }
            }.padding(20).offset(x:x*14,y:y*10)
            LinearGradient(colors:[.clear,.white.opacity(0.23),.clear],startPoint:.topLeading,endPoint:.bottomTrailing)
                .frame(width:width*0.38).skewForLight().offset(x:width*0.12+x*120,y:y*55).blendMode(.overlay)
        }.frame(width:width*Tokens.heroRatio,height:height).continuous(34).shadow(color:.black.opacity(0.42),radius:20,y:14)
    }
}
private extension View {
    func skewForLight() -> some View { rotationEffect(.degrees(22)).scaleEffect(y:1.5) }
}

struct LineProgress: View {
    let fraction: Double
    var body: some View {
        GeometryReader { g in
            Capsule().fill(.white.opacity(0.14))
            Capsule().fill(Ink.cyan).frame(width:g.size.width*min(max(0,fraction),1)).shimmer()
        }.frame(height:3)
    }
}
private struct ContinueRail: View {
    @EnvironmentObject var app: Cinema
    let portal: Namespace.ID
    var items: [Movie] {
        app.catalogue.filter { m in app.history.keys.contains { $0.hasPrefix(m.id+":") } }
    }
    private func card(for movie: Movie) -> some View {
        let prefix = movie.id + ":"
        let entries = app.history.filter { $0.key.hasPrefix(prefix) }
        let latest: History? = entries.values.max { $0.date < $1.date }
        let remaining = (latest?.total ?? 0) - (latest?.time ?? 0)
        let minutes = Int(max(0, remaining) / 60)
        return Button { app.play(movie) } label: {
            Artwork(movie:movie,wide:true).frame(width:220,height:124)
                .overlay(alignment:.bottom) {
                    VStack(spacing:8) {
                        Text("\(movie.title) · 剩余 \(minutes) 分钟").font(Ink.card).lineLimit(1)
                        LineProgress(fraction:latest?.fraction ?? 0)
                    }.padding(10).background(LinearGradient(colors:[.clear,Ink.black.opacity(0.8)],startPoint:.top,endPoint:.bottom))
                }.continuous(18)
        }
    }
    var body: some View {
        if !items.isEmpty {
            VStack(alignment:.leading,spacing:12) {
                HStack {
                    Text("继续观看").font(Ink.section)
                    Spacer()
                    Button("全部  ›") { app.expanded = Shelf(id:"history",title:"继续观看",items:items) }.font(Ink.card)
                }.padding(.horizontal,20)
                ScrollView(.horizontal) {
                    LazyHStack(spacing:12) {
                        ForEach(items) { movie in card(for:movie) }
                    }.padding(.horizontal,20)
                }.scrollIndicators(.hidden)
            }
        }
    }
}

private struct Finder: View {
    @EnvironmentObject var app: Cinema
    let portal: Namespace.ID
    @State var query = ""
    @State var remote = [Movie]()
    @State private var loading = false
    private var local: [Movie] { app.wall.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) } }
    private var online: [Movie] { query.isEmpty ? app.catalogue.filter { $0.localID == nil }:remote }
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            Text("搜索").font(Ink.hero)
            HStack {
                Image(systemName:"magnifyingglass").foregroundStyle(Ink.cyan)
                TextField("搜索影片、剧集和订阅源",text:$query).autocorrectionDisabled()
                if loading { ProgressView() }
                if !query.isEmpty { Button { query = "" } label: { Image(systemName:"xmark.circle.fill") } }
            }.padding(.horizontal,18).frame(height:50).bubble().iridescent()
            ScrollView(.horizontal) {
                HStack {
                    ForEach(Array(app.catalogue.prefix(8))) { m in
                        Button(m.title) { query = m.title }.font(.caption.bold()).padding(10).bubble()
                    }
                }
            }.scrollIndicators(.hidden)
            ScrollView {
                LazyVStack(alignment:.leading,spacing:12) {
                    results("本地 / 私库",local.filter { !app.isSubscription($0) })
                    results("订阅源",local.filter { app.isSubscription($0) })
                    results("在线片库",online)
                    if local.isEmpty && online.isEmpty && !loading { Text("暂无匹配影片").foregroundStyle(Ink.secondary) }
                }.padding(.bottom,144)
            }.scrollDismissesKeyboard(.interactively)
        }.padding(.horizontal,18).padding(.top,18)
            .task(id:query) {
                remote = []
                loading = false
                let q = query.trimmingCharacters(in:.whitespacesAndNewlines)
                guard !q.isEmpty else { return }
                loading = true
                try? await Task.sleep(for:.milliseconds(260))
                if Task.isCancelled { return }
                var hits = (try? await app.backend?.search(q)) ?? []
                if hits.isEmpty { hits = (try? await app.scraper.search(q)) ?? [] }
                guard !Task.isCancelled else { return }
                remote = hits
                loading = false
            }
    }
    @ViewBuilder private func results(_ name: String,_ rows: [Movie]) -> some View {
        if !rows.isEmpty {
            Text(name).font(Ink.section)
            ForEach(rows) { m in
                Button { app.show(m,"result"+m.id) } label: {
                    HStack(spacing:14) {
                        Artwork(movie:m).frame(width:54,height:76).continuous(12)
                        VStack(alignment:.leading,spacing:6) {
                            Tag(source(m))
                            Text(m.title).font(Ink.card).lineLimit(1)
                            Text(m.subtitle).font(.caption).foregroundStyle(Ink.secondary).lineLimit(1)
                        }
                        Spacer()
                        Image(systemName:"chevron.right").font(.caption).foregroundStyle(Ink.secondary)
                    }.padding(10).pane(20)
                }
            }
        }
    }
    private func source(_ m: Movie) -> String {
        if app.isSubscription(m) { return "TVBox" }
        if let row = app.library[m.id] { return app.connections.first { $0.id == row.source }?.label ?? "本地" }
        return app.offline ? "TMDB 资料":"在线片库"
    }
}
