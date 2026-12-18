import SwiftUI
import CoreMotion
import UIKit

struct Theatre: View {
    @EnvironmentObject private var app: Cinema
    @Namespace private var portal
    @State private var orbMovie: Movie?
    @State private var orbPhase = 0
    @State private var orbDismissing = false
    @State private var lastPlayed: Movie?
    @State private var orbTask: Task<Void,Never>?

    private var holdsSplash: Bool { ProcessInfo.processInfo.arguments.contains("-PrismSplashHold") }
    private var isUITest: Bool { ProcessInfo.processInfo.arguments.contains("-PrismUITest") }
    private var showsSplash: Bool {
        if app.splashDone { return false }
        if holdsSplash { return true }
        if isUITest { return false }
        return true
    }

    var body: some View {
        let paletteMovie = app.backdropPaletteMovie ?? BuiltInSeedCatalog.films[0]
        let palette = ArtworkCache.shared.palette(for:paletteMovie)
        ZStack(alignment:.top) {
            FluidBackdrop(colors:palette).id(app.backdropPaletteMovie?.id ?? "seed")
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
                                LinearGradient(colors:[.clear,Ink.black.opacity(0.92)],startPoint:.top,endPoint:.bottom)
                                    .frame(height:88)
                                Ink.black.opacity(0.92).frame(height:geo.safeAreaInsets.bottom)
                            }.frame(width:geo.size.width,height:geo.size.height+geo.safeAreaInsets.bottom)
                        }.allowsHitTesting(false).accessibilityHidden(true)
                        GravityCore()
                    }
                }
                if let shelf = app.expanded {
                    AllMovies(shelf:shelf,portal:portal)
                        .interactiveDismiss { withAnimation(Motion.stage) { app.expanded = nil } }
                        .id("all-"+shelf.id)
                }
                if let focus = app.detail {
                    Detail(focus:focus,portal:portal).id(focus.key)
                        .interactiveDismiss { withAnimation(Motion.stage) { app.detail = nil } }
                }
            }
            .blur(radius:app.preview == nil ? 0:18)
            .allowsHitTesting(app.preview == nil && !app.binding && !app.showSettings && !app.adding && !app.sourceGuide && app.playing == nil)
            if let focus = app.preview { Peek(focus:focus,portal:portal) }
            if app.sourceGuide { SourceGuide().transition(.opacity) }
            if app.showSettings { MoreSettings().transition(.move(edge:.bottom)) }
            if app.adding { AddSource() }
            if app.binding { BindCard() }
            if let selection = app.playing {
                PlayerScreen(item:selection,store:app).id(selection.id)
                    .transition(.scale(scale:0.92).combined(with:.opacity)).background(Ink.black.ignoresSafeArea())
            }
            if let movie = orbMovie {
                PlaybackLaunchOrb(movie:movie,phase:orbPhase,dismissing:orbDismissing)
                    .zIndex(12)
            }
            DynamicPill().zIndex(9)
            if showsSplash {
                LaunchSplash(hold:holdsSplash) {
                    withAnimation(.easeOut(duration:0.18)) { app.splashDone = true }
                }.transition(.opacity).zIndex(20)
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity).statusBarHidden(app.playing != nil)
        .keyboardTools()
        .onChange(of:app.playing != nil) { _, active in Orientation.movie(active) }
        .onChange(of:app.playing?.id) { _, newValue in
            if let selection = app.playing {
                lastPlayed = selection.movie
                app.backdropMovie = selection.movie
                startOrb(selection.movie)
            } else if let last = lastPlayed {
                exitOrb(last)
            }
        }
    }

    private func startOrb(_ movie: Movie) {
        orbTask?.cancel()
        orbMovie = movie
        orbDismissing = false
        orbPhase = 0
        withAnimation(.spring(response:0.20,dampingFraction:0.72)) { orbPhase = 1 }
        UIImpactFeedbackGenerator(style:.light).impactOccurred()
        orbTask = Task { @MainActor in
            try? await Task.sleep(for:.milliseconds(180))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response:0.18,dampingFraction:0.62)) { orbPhase = 2 }
            UIImpactFeedbackGenerator(style:.soft).impactOccurred()
            try? await Task.sleep(for:.milliseconds(180))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response:0.24,dampingFraction:0.72)) { orbPhase = 3 }
            UIImpactFeedbackGenerator(style:.rigid).impactOccurred()
            try? await Task.sleep(for:.milliseconds(120))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration:0.14)) { orbMovie = nil }
        }
    }

    private func exitOrb(_ movie: Movie) {
        orbTask?.cancel()
        orbMovie = movie
        orbDismissing = false
        orbPhase = 3
        withAnimation(.spring(response:0.30,dampingFraction:0.78)) {
            orbDismissing = true
            orbPhase = 1
        }
        orbTask = Task { @MainActor in
            try? await Task.sleep(for:.milliseconds(320))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration:0.14)) { orbMovie = nil }
        }
    }
}

struct PlaybackLaunchOrb: View {
    let movie: Movie
    let phase: Int
    let dismissing: Bool
    var body: some View {
        GeometryReader { geo in
            let full = max(geo.size.width,geo.size.height) * 1.55
            let width: CGFloat = phase <= 1 ? (phase == 0 ? min(geo.size.width*0.52,210) : 68) : (phase == 2 ? 76 : full)
            let height: CGFloat = phase <= 0 ? width * 1.42 : (phase <= 2 ? width : full * 0.62)
            ZStack {
                Circle().fill(RadialGradient(colors:[Color(rgb:0x38BDF8).opacity(0.42),Color(rgb:0x8B5CF6).opacity(0.22),.clear],
                                             center:.center,startRadius:8,endRadius:width*0.8))
                    .frame(width:width*1.8,height:width*1.8).opacity(phase >= 2 ? 0.9:0.55)
                Artwork(movie:movie).frame(width:width,height:height)
                    .clipShape(phase <= 0 ? ErasedShape(RoundedRectangle(cornerRadius:24,style:.continuous)):ErasedShape(Circle()))
                    .overlay {
                        if phase >= 1 {
                            Circle().strokeBorder(AngularGradient(colors:[Ink.cyan,Ink.violet,Ink.gold,Ink.cyan],center:.center),lineWidth:2)
                        }
                    }
                    .shadow(color:Ink.cyan.opacity(0.55),radius:phase >= 3 ? 40:18)
                    .rotationEffect(.degrees(phase >= 3 ? 90:0))
                    .scaleEffect(phase >= 3 ? (dismissing ? 0.9:1):1)
                    .opacity(phase >= 3 ? (dismissing ? 0.1:0.94):1)
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
            .animation(.spring(response:0.24,dampingFraction:0.72),value:phase)
        }.ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct ErasedShape: Shape {
    let builder: (CGRect) -> Path
    init<S: Shape>(_ shape: S) { builder = { shape.path(in:$0) } }
    func path(in rect: CGRect) -> Path { builder(rect) }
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
                Text("当前仅展示影片资料，去片库添加 TVBox 订阅或媒体源即可播放")
                    .font(Ink.card).foregroundStyle(Ink.secondary)
                Button { app.chooseSource() } label: {
                    Label("去片库添加来源",systemImage:"plus").cta()
                }.accessibilityIdentifier("guideLibrary")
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
                }.scrollDismissesKeyboard(.interactively).scrollIndicators(.hidden)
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
            Mosaic(rows:shelf.items,portal:portal,scope:"wall")
                .padding(.horizontal,20)
        }.scrollDismissesKeyboard(.interactively).ignoresSafeArea(edges:[.top,.bottom])
            .background {
                ZStack {
                    Ink.black
                    FluidBackdrop(colors: shelf.items.first.map { ArtworkCache.shared.palette(for: $0) } ?? [])
                }.ignoresSafeArea()
            }
            .accessibilityIdentifier("allMovies")
    }
}

private struct HomeScreen: View {
    @EnvironmentObject var app: Cinema
    let portal: Namespace.ID
    @State private var selection: String?
    @State private var spin = 0.0
    @State private var rich: Movie?
    @State private var stage = HomeStage(scrollOffset:0)
    @State private var touchPaused = false
    @State private var resumeDate = Date.distantPast
    @State private var genreFilter = "全部"
    private var uiTest: Bool { ProcessInfo.processInfo.arguments.contains("-PrismUITest") }

    private var curated: HomeCuratorResult { app.curatedHome }
    private var films: [Movie] { curated.heroPool }
    private func featured(_ movie: Movie) -> Movie {
        guard let rich, rich.id == movie.id else { return movie }
        var result = movie
        result.logo_url = movie.logo_url ?? rich.logo_url
        result.genres = movie.genres?.isEmpty == false ? movie.genres : rich.genres
        result.poster_url = movie.poster_url ?? rich.poster_url
        result.backdrop_url = movie.backdrop_url ?? rich.backdrop_url
        result.overview = movie.overview?.isEmpty == false ? movie.overview : rich.overview
        result.director = movie.director ?? rich.director
        result.runtime = movie.runtime ?? rich.runtime
        result.seasons = movie.seasons ?? rich.seasons
        return result
    }
    private var current: Movie? {
        if let selection, let hit = films.first(where:{ $0.id == selection }) { return featured(hit) }
        return films.first.map(featured)
    }
    private var ranking: [Movie] {
        let source = films.isEmpty ? Array(BuiltInSeedCatalog.films) : films
        let unique = HomeCurator.unique(source)
        return Array(unique.sorted { ($0.rating ?? 0) > ($1.rating ?? 0) }.prefix(10))
    }
    private var wallPool: [Movie] {
        if app.hasRealUserSource { return app.realUserMovies }
        return HomeCurator.unique(BuiltInSeedCatalog.films + app.fixtureMovies)
    }
    private var wallMovies: [Movie] { HomeCurator.filter(wallPool,genre:genreFilter) }

    private func random() {
        let pool = films.filter { $0.id != current?.id }
        let top = pool.filter { ($0.rating ?? 0) >= 7.5 }
        guard let pick = top.randomElement() ?? pool.randomElement() else { app.notice("暂无其他影片"); return }
        Motion.snappyPop.fire()
        withAnimation(.easeInOut(duration:0.4)) { spin += 360 }
        Task { try? await Task.sleep(for:.milliseconds(120)); withAnimation(.easeInOut(duration:0.5)) { selection = pick.id } }
    }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            ScrollViewReader { reader in
                VStack(spacing:0) {
                    header(reader,width)
                    ScrollView {
                        VStack(spacing:0) {
                            GeometryReader { probe in
                                let y = probe.frame(in:.named("feed")).minY
                                Color.clear.onChange(of:y) { _, value in stage = HomeStage(scrollOffset:-value) }
                            }.frame(height:1).id("stageTop")
                            if films.isEmpty {
                                liveOnlyEmpty
                            } else {
                                heroStage(width:width).padding(.top,4)
                                if let movie = current {
                                    heroInfo(movie).padding(.top,10)
                                    actions(movie).padding(.top,12)
                                }
                            }
                            modules.padding(.top,30)
                        }
                    }.scrollDismissesKeyboard(.interactively).coordinateSpace(name:"feed").scrollIndicators(.hidden)
                        .refreshable { await app.refresh() }
                }
            }
        }
        .task(id:current?.id) {
            rich = nil
            guard let current, !current.referenceOnly, current.localID == nil, current.logo_url == nil else { return }
            let result = try? await app.scraper.detail(current)
            if !Task.isCancelled { rich = result }
        }
        .task(id:films.map(\.id).joined(separator:"|")) {
            if selection == nil || !films.contains(where:{ $0.id == selection }) {
                selection = films.first?.id
            }
            guard !uiTest, films.count > 1 else { return }
            var last = Date()
            while !Task.isCancelled {
                try? await Task.sleep(for:.milliseconds(250))
                if app.tab == 0, app.playing == nil, app.detail == nil, !touchPaused,
                   Date() >= resumeDate, Date().timeIntervalSince(last) >= 4.5 {
                    last = Date()
                    advance()
                } else if touchPaused || Date() < resumeDate {
                    last = Date()
                }
            }
        }
        .onChange(of:selection) { _, _ in
            resumeDate = Date().addingTimeInterval(4)
            if let movie = current { app.backdropMovie = movie }
        }
        .onAppear {
            if selection == nil { selection = films.first?.id }
            if let movie = current { app.backdropMovie = movie }
        }
    }

    private func advance() {
        guard films.count > 1 else { return }
        let idx = films.firstIndex { $0.id == selection } ?? 0
        let next = films[(idx+1) % films.count].id
        withAnimation(.easeInOut(duration:0.55)) { selection = next }
    }

    private func header(_ reader: ScrollViewProxy,_ width: CGFloat) -> some View {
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
                        Image(systemName:app.needsSource(current) ? "plus" : "play.fill").font(.system(size:12,weight:.bold))
                            .foregroundStyle(Ink.black).frame(width:28,height:28).background(.white,in:Circle())
                            .frame(width:44,height:44).contentShape(Rectangle())
                    }.accessibilityLabel((app.needsSource(current) ? "添加来源" : "播放")+current.title).accessibilityIdentifier("miniPlay")
                }.frame(width:HomeStage.capsuleWidth(width)).bubble().iridescent()
                    .transition(.scale(scale:0.76,anchor:.top).combined(with:.opacity))
            }
        }.frame(height:56).animation(.spring(response:0.42,dampingFraction:0.78),value:stage.miniature)
    }

    // MARK: 120Hz native CoverFlow stage

    private func heroStage(width: CGFloat) -> some View {
        let cardWidth = min(width * 0.72, 310)
        let stageHeight = min(420, max(340, width * 0.98))
        // 显式类型，避免 SwiftUI 链式表达式拖垮类型检查器。
        let tiltDegrees: Double = stage.degrees * 0.55
        let foldScale: CGFloat = CGFloat(1 - 0.16 * stage.fold)
        let foldOpacity: Double = 1 - 0.65 * stage.fold
        return ZStack(alignment:.bottom) {
            heroScroll(cardWidth:cardWidth,stageHeight:stageHeight,containerWidth:width)
            heroStageShadow(cardWidth:cardWidth)
        }
        .frame(height:stageHeight)
        .rotation3DEffect(.degrees(tiltDegrees),axis:(x:1,y:0,z:0),anchor:.top,perspective:0.55)
        .scaleEffect(foldScale,anchor:.top)
        .opacity(foldOpacity)
        .allowsHitTesting(stage.fold < 0.5)
    }

    private func heroStageShadow(cardWidth: CGFloat) -> some View {
        let shadowRadius: CGFloat = cardWidth * 0.55
        return Ellipse()
            .fill(RadialGradient(colors:[.black.opacity(0.55),.clear],center:.center,startRadius:4,endRadius:shadowRadius))
            .frame(width:cardWidth * 1.08,height:34)
            .offset(y:-2)
            .blur(radius:4)
            .allowsHitTesting(false)
    }

    private func heroScroll(cardWidth: CGFloat,stageHeight: CGFloat,containerWidth: CGFloat) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing:14) {
                ForEach(films) { movie in
                    heroCell(movie,width:cardWidth,height:stageHeight-28)
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal,(containerWidth-cardWidth)/2)
            .padding(.bottom,26)
        }
        .scrollTargetBehavior(.viewAligned)
        .scrollPosition(id:$selection)
        .scrollIndicators(.hidden)
        .frame(height:stageHeight)
        .simultaneousGesture(DragGesture(minimumDistance:0).onChanged { _ in
            touchPaused = true
            resumeDate = Date().addingTimeInterval(4)
        }.onEnded { _ in
            touchPaused = false
            resumeDate = Date().addingTimeInterval(4)
        })
    }

    private func heroCell(_ movie: Movie,width: CGFloat,height: CGFloat) -> some View {
        let identifier = selection == movie.id ? "heroTouch":"hero-\(movie.id)"
        return heroCard(movie,width:width,height:height)
            .id(movie.id)
            .visualEffect { content, proxy in
                let frame = proxy.frame(in:.scrollView(axis:.horizontal))
                let container = proxy.bounds(of:.scrollView(axis:.horizontal))?.width ?? frame.width * 3
                let half = max(container / 2,1)
                let raw = (frame.midX - container/2) / half
                let norm = max(-1,min(1,raw * 1.55))
                let angle = Double(norm) * 32
                let scale = 1 - abs(norm) * 0.17
                let alpha = Double(1 - abs(norm) * 0.35)
                let dim = Double(-0.14 * abs(norm))
                return content
                    .rotation3DEffect(.degrees(angle),axis:(x:0,y:1,z:0),perspective:0.55)
                    .scaleEffect(scale)
                    .opacity(alpha)
                    .brightness(dim)
            }
            .accessibilityElement(children:.ignore)
            .accessibilityLabel(movie.title)
            .accessibilityIdentifier(identifier)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { app.show(movie,"hero"+movie.id) }
    }

    private func heroCard(_ movie: Movie, width: CGFloat, height: CGFloat) -> some View {
        ZStack(alignment:.bottomLeading) {
            Artwork(movie:movie).frame(width:width,height:height).continuous(30)
                .overlay(RoundedRectangle(cornerRadius:30,style:.continuous).strokeBorder(Ink.rim,lineWidth:0.8))
                .overlay(alignment:.bottom) {
                    LinearGradient(colors:[.clear,Ink.black.opacity(0.82)],startPoint:.center,endPoint:.bottom)
                        .frame(height:height*0.42).continuous(30).allowsHitTesting(false)
                }
            // 完整片名/导演片长/剧情由下方 heroInfo 居中呈现，卡内只留画质标与评分胶囊。
            VStack(alignment:.leading,spacing:8) {
                Specs(movie:movie)
            }.padding(18)
        }
        .overlay(alignment:.topTrailing) {
            if let rating = movie.rating {
                Text(String(format:"★ %.1f",rating))
                    .font(.caption.bold()).foregroundStyle(.white)
                    .padding(.horizontal,10).padding(.vertical,6)
                    .background(.ultraThinMaterial,in:Capsule())
                    .overlay(Capsule().strokeBorder(Ink.rim,lineWidth:0.5))
                    .padding(14)
                    .allowsHitTesting(false)
            }
        }
        .frame(width:width,height:height)
        .shadow(color:Color(rgb:0x02040A).opacity(0.62),radius:24,y:16)
        .contentShape(RoundedRectangle(cornerRadius:30,style:.continuous))
        .onTapGesture { app.show(movie,"hero"+movie.id) }
        .onLongPressGesture(minimumDuration:0.32) { app.show(movie,"hero"+movie.id,hold:true) }
    }

    @ViewBuilder private func titleBlock(_ movie: Movie) -> some View {
        if movie.logo_url != nil {
            TitleLogo(movie:movie).frame(maxWidth:280,maxHeight:58)
        } else {
            Text(movie.title).font(.system(size:32,weight:.heavy,design:.rounded))
                .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.7)
                .foregroundStyle(LinearGradient(colors:[.white,Color(rgb:0xBAE6FD),Color(rgb:0xDDD6FE)],startPoint:.leading,endPoint:.trailing))
                .shadow(color:Color(rgb:0x38BDF8).opacity(0.22),radius:10)
        }
    }

    private func heroInfo(_ movie: Movie) -> some View {
        VStack(spacing:8) {
            titleBlock(movie)
            let meta = [
                movie.year.map(String.init),
                movie.genres?.prefix(2).joined(separator:" / "),
                movie.runtime.map { "\($0) 分钟" },
                movie.director
            ].compactMap { $0?.nonEmpty }.joined(separator:" · ")
            if !meta.isEmpty {
                Text(meta).font(.system(size:12,weight:.semibold)).foregroundStyle(.white.opacity(0.70))
                    .lineLimit(1).minimumScaleFactor(0.72).padding(.horizontal,24)
            }
            if let overview = movie.overview?.nonEmpty {
                Text(overview).font(.system(size:14,weight:.medium)).lineSpacing(3)
                    .multilineTextAlignment(.center).lineLimit(2)
                    .foregroundStyle(.white.opacity(0.76)).padding(.horizontal,26)
                    .fixedSize(horizontal:false,vertical:true)
            }
        }.id(movie.id).transition(.opacity)
        .animation(.easeInOut(duration:0.35),value:movie.id)
    }

    private func actions(_ movie: Movie) -> some View {
        HStack(spacing:12) {
            CrystalPlayButton(title:playText(movie),action:{
                if app.needsSource(movie) { app.show(movie,"hero"+movie.id) } else { app.play(movie) }
            })
                .accessibilityIdentifier("play")
            Button { app.favorite(movie) } label: {
                Image(systemName:app.favorites.contains(movie.id) ? "star.fill":"star")
                    .font(.system(size:19,weight:.semibold))
                    .foregroundStyle(app.favorites.contains(movie.id) ? Ink.gold:Ink.primary)
                    .frame(width:52,height:52).bubble().iridescent(26)
                    .shadow(color:Ink.gold.opacity(app.favorites.contains(movie.id) ? 0.42:0.12),radius:12)
            }.accessibilityLabel("收藏").accessibilityIdentifier("heroFavorite")
        }.opacity(max(0,1-stage.fold*2)).allowsHitTesting(stage.fold < 0.45)
    }

    @ViewBuilder private var modules: some View {
        VStack(spacing:30) {
            if curated.onlyLive && films.isEmpty {
                EmptyView()
            } else {
                ContinueRail(portal:portal)
                TodayBento(films:films)
                RankingRail(movies:ranking,portal:portal)
                if !app.hasRealUserSource && !app.liveChannels.isEmpty {
                    LiveTVBand(channels:app.liveChannels)
                } else if !curated.live.isEmpty {
                    LiveTVBand(channels:curated.live)
                }
                AllLibraryWall(movies:wallMovies,all:wallPool,genre:$genreFilter,portal:portal)
            }
        }
        .padding(.bottom,150).frame(maxWidth:.infinity)
        .background {
            VStack(spacing:0) {
                LinearGradient(colors:[.clear,Ink.black.opacity(0.45),Ink.black.opacity(0.92)],startPoint:.top,endPoint:.bottom)
                    .frame(height:110)
                Ink.black.opacity(0.92)
            }.padding(.top,-110).opacity(stage.fold).allowsHitTesting(false)
        }
    }

    private var liveOnlyEmpty: some View {
        VStack(spacing:18) {
            if app.liveChannels.isEmpty {
                Image(systemName:"triangle").font(.system(size:76,weight:.ultraLight)).foregroundStyle(Ink.prism)
                Text("从你的片库开始").font(Ink.section)
                Button("添加来源") { app.adding = true }.padding().bubble().accessibilityIdentifier("homeAddSource")
                if app.loading { ProgressView() }
            } else {
                Text("实时电视直播").font(Ink.section).padding(.top,18)
                Text("仅检测到直播源 · 添加点播源后即可解锁 4K 海报墙").font(.caption).foregroundStyle(Ink.secondary)
                LiveTVHall(channels:app.liveChannels)
                Button { app.adding = true } label: { Label("添加点播源",systemImage:"plus").padding(12).bubble() }
                    .accessibilityIdentifier("homeAddSource")
            }
        }.padding(.horizontal,18).padding(.top,20)
    }

    func playText(_ movie: Movie) -> String {
        if app.needsSource(movie) { return "查看简介" }
        guard let item = app.resume(movie),let record = app.history[item.id] else { return "立即播放" }
        return "继续 · "+clockText(record.time)
    }
}

struct CrystalPlayButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94:1)
            .brightness(configuration.isPressed ? 0.08:0)
            .animation(.spring(response:0.28,dampingFraction:0.72),value:configuration.isPressed)
    }
}

struct CrystalPlayButton: View {
    let title: String
    let action: () -> Void
    @State private var flow = false
    var body: some View {
        Button {
            Motion.snappyPop.fire()
            action()
        } label: {
            HStack(spacing:9) {
                Image(systemName:title == "查看简介" ? "info.circle" : "play.fill").font(.system(size:14,weight:.bold))
                Text(title).font(.system(size:15,weight:.bold)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(.white).padding(.horizontal,22).frame(height:52)
            .background {
                ZStack {
                    Capsule().fill(.ultraThinMaterial)
                    Capsule().fill(LinearGradient(colors:[Ink.cyan.opacity(0.30),Ink.violet.opacity(0.32),Ink.gold.opacity(0.26)],
                                                  startPoint:flow ? .topLeading:.bottomLeading,endPoint:flow ? .bottomTrailing:.topTrailing))
                }
            }
            .overlay {
                Capsule().strokeBorder(AngularGradient(colors:[Ink.cyan,Ink.violet,Ink.gold,Ink.cyan],center:.center,angle:.degrees(flow ? 360:0)),
                                        lineWidth:1.4).opacity(0.9)
            }
            .shadow(color:Ink.cyan.opacity(0.30),radius:14,y:6)
            .clipShape(Capsule())
        }.buttonStyle(CrystalPlayButtonStyle())
        .onAppear { withAnimation(.linear(duration:4).repeatForever(autoreverses:false)) { flow = true } }
    }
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

struct ContinueRail: View {
    @EnvironmentObject var app: Cinema
    let portal: Namespace.ID
    var items: [Movie] {
        app.continuing
    }
    private func card(for movie: Movie) -> some View {
        let prefix = movie.id + ":"
        let entries = app.history.filter { $0.key.hasPrefix(prefix) }
        let latest: History? = entries.values.max { $0.date < $1.date }
        let remaining = (latest?.total ?? 0) - (latest?.time ?? 0)
        let minutes = Int(max(0, remaining) / 60)
        return Button { app.play(movie) } label: {
            Artwork(movie:movie,wide:true).frame(width:236,height:133)
                .overlay(alignment:.bottom) {
                    VStack(spacing:8) {
                        HStack {
                            Text(movie.title).font(Ink.card).lineLimit(1)
                            Spacer()
                            Text("剩余 \(minutes) 分钟").font(.caption2).foregroundStyle(.white.opacity(0.75))
                        }
                        LineProgress(fraction:latest?.fraction ?? 0)
                    }.padding(10).background(LinearGradient(colors:[.clear,Ink.black.opacity(0.86)],startPoint:.top,endPoint:.bottom))
                }.continuous(18)
        }.contextMenu { Button("移除观看记录",role:.destructive) { app.forgetHistory(movie) } }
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
                }.scrollDismissesKeyboard(.interactively).scrollIndicators(.hidden)
            }
            .padding(.bottom,4)
        }
    }
}

private struct TodayBento: View {
    @EnvironmentObject var app: Cinema
    let films: [Movie]
    var body: some View {
        let unique = HomeCurator.unique(films)
        if unique.count >= 3 {
            let left = unique[0]
            let right = [unique[1], unique[2]]
            VStack(alignment:.leading,spacing:12) {
                Text("今日焦距").font(Ink.section).padding(.horizontal,20)
                HStack(spacing:10) {
                    Button { app.show(left,"bento"+left.id) } label: {
                        Artwork(movie:left).frame(width:146,height:248)
                            .overlay(alignment:.bottom) {
                                LinearGradient(colors:[.clear,Ink.black.opacity(0.86)],startPoint:.center,endPoint:.bottom)
                                    .overlay(alignment:.bottomLeading) {
                                        VStack(alignment:.leading,spacing:3) {
                                            Text(left.title).font(Ink.card).lineLimit(1)
                                            if let year = left.year { Text(String(year)).font(.caption2).foregroundStyle(.secondary) }
                                        }.padding(10)
                                    }
                            }.continuous(22).shadow(color:.black.opacity(0.45),radius:12,y:8)
                    }.accessibilityIdentifier("bentoMain")
                    VStack(spacing:10) {
                        ForEach(Array(right.enumerated()),id:\.element.id) { index, movie in
                            Button { app.show(movie,"bento"+movie.id) } label: {
                                Artwork(movie:movie,wide:true).frame(height:119)
                                    .overlay(alignment:.bottomLeading) {
                                        Text(movie.title).font(Ink.card).lineLimit(1).padding(9)
                                            .frame(maxWidth:.infinity,alignment:.leading)
                                            .background(LinearGradient(colors:[.clear,Ink.black.opacity(0.82)],startPoint:.top,endPoint:.bottom))
                                    }.continuous(18)
                            }.accessibilityIdentifier("bento\(index)")
                        }
                    }
                }.padding(.horizontal,20)
            }
        }
    }
}

private struct OutlinedNumber: View {
    let number: Int
    var body: some View {
        ZStack {
            ForEach(Array([(-2,0),(2,0),(0,-2),(0,2),(-1.4,-1.4),(1.4,-1.4),(-1.4,1.4),(1.4,1.4)].enumerated()),id:\.offset) { _, p in
                Text("\(number)").font(.system(size:72,weight:.black,design:.rounded))
                    .foregroundStyle(.white.opacity(0.92)).offset(x:p.0,y:p.1)
            }
            Text("\(number)").font(.system(size:72,weight:.black,design:.rounded))
                .foregroundStyle(LinearGradient(colors:[Color(rgb:0x1B2436),Color(rgb:0x070A12)],startPoint:.top,endPoint:.bottom))
        }
    }
}

private struct RankingRail: View {
    @EnvironmentObject var app: Cinema
    let movies: [Movie]
    let portal: Namespace.ID
    var body: some View {
        if !movies.isEmpty {
            VStack(alignment:.leading,spacing:12) {
                Text("片库高分榜").font(Ink.section).padding(.horizontal,20)
                ScrollView(.horizontal) {
                    LazyHStack(spacing:14) {
                        ForEach(Array(movies.enumerated()),id:\.element.id) { index, movie in
                            Button { app.show(movie,"rank\(movie.id)") } label: {
                                Artwork(movie:movie).frame(width:136,height:196)
                                    .continuous(20)
                                    .overlay(alignment:.bottomLeading) {
                                        OutlinedNumber(number:index+1).offset(x:-4,y:22)
                                    }
                                    .padding(.bottom,16)
                            }.accessibilityIdentifier("rank\(index)")
                        }
                    }.padding(.horizontal,20)
                }.scrollIndicators(.hidden)
            }
            .padding(.bottom,12)
        }
    }
}

private struct AllLibraryWall: View {
    @EnvironmentObject var app: Cinema
    let movies: [Movie]
    let all: [Movie]
    @Binding var genre: String
    let portal: Namespace.ID
    private let genres = ["全部","电影","剧集","动画","纪录片"]
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("全部片库").font(Ink.section).padding(.horizontal,20)
            ScrollView(.horizontal) {
                HStack(spacing:8) {
                    ForEach(genres,id:\.self) { name in
                        Button {
                            Motion.magneticTick.fire()
                            withAnimation(Motion.pop) { genre = name }
                        } label: {
                            Text(name).font(.caption.bold()).padding(.horizontal,13).frame(height:32)
                                .foregroundStyle(genre == name ? Ink.black:Ink.primary)
                                .background {
                                    if genre == name { Capsule().fill(LinearGradient(colors:[.white,Ink.cyan],startPoint:.leading,endPoint:.trailing)) }
                                    else { Capsule().fill(.white.opacity(0.08)).overlay(Capsule().strokeBorder(Ink.rim,lineWidth:0.5)) }
                                }
                        }.accessibilityIdentifier("homeGenre-"+name)
                    }
                }.padding(.horizontal,20)
            }.scrollIndicators(.hidden)
            LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:8),count:3),spacing:14) {
                ForEach(movies) { movie in
                    Button { app.show(movie,"wall"+movie.id) } label: {
                        VStack(alignment:.leading,spacing:6) {
                            Color.clear.aspectRatio(2/3,contentMode:.fit)
                                .overlay { Artwork(movie:movie) }
                                .continuous(14)
                                .overlay(RoundedRectangle(cornerRadius:14,style:.continuous).strokeBorder(Ink.rim,lineWidth:0.5))
                                .overlay(alignment:.topTrailing) {
                                    if let rating = movie.rating { Tag(String(format:"★ %.1f",rating),Ink.gold).padding(5) }
                                    else if movie.localID != nil { Tag("私库",Ink.green).padding(5) }
                                }
                            Text(movie.title).font(.system(size:12,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                        }
                    }.accessibilityIdentifier("homeWall-"+movie.id)
                }
            }.padding(.horizontal,14)
            if movies.isEmpty && !all.isEmpty {
                Text("该题材暂无影片").font(.caption).foregroundStyle(Ink.secondary).padding(.horizontal,20)
            }
        }
    }
}

struct Mosaic: View {
    @EnvironmentObject var app: Cinema
    let rows: [Movie]
    let portal: Namespace.ID
    let scope: String
    var body: some View {
        LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:9),count:3),spacing:16) {
            ForEach(rows) { m in
                let key = scope + m.id
                VStack(alignment:.leading,spacing:6) {
                    Color.clear.aspectRatio(2.0/3,contentMode:.fit)
                        .overlay { Artwork(movie:m) }.continuous(15)
                        .overlay(RoundedRectangle(cornerRadius:15,style:.continuous).strokeBorder(Ink.rim,lineWidth:0.55))
                        .posterSource(key,portal,hidden:app.preview?.key == key || app.detail?.key == key)
                        .overlay(alignment:.topTrailing) {
                            if let sub = app.library[m.id]?.subscription { Tag(sub.live ? "直播":"订阅",Ink.green).padding(5) }
                            else if m.localID != nil { Tag("私库",Ink.green).padding(5) }
                            else if let rating = m.rating { Tag(String(format:"★ %.1f",rating),Ink.gold).padding(5) }
                        }
                    Text(m.title).font(.system(size:13,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                }.contentShape(Rectangle())
                    .gesture(LongPressGesture(minimumDuration:0.28).exclusively(before:TapGesture()).onEnded { value in
                        switch value {
                        case .first: app.show(m,key,hold:true)
                        case .second: app.show(m,key)
                        }
                    })
                    .accessibilityElement(children:.combine).accessibilityAddTraits(.isButton).accessibilityIdentifier(key)
                    .accessibilityAction { app.show(m,key) }
            }
        }
    }
}
