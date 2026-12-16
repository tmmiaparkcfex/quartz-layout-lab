import SwiftUI

struct Theatre: View {
    @EnvironmentObject private var app: Cinema
    @Namespace private var portal
    var body: some View {
        ZStack(alignment:.top) {
            Ink.black.ignoresSafeArea()
            ZStack {
                ZStack(alignment:.bottom) {
                    switch app.tab {
                    case 1: Garage(portal:portal)
                    case 2: Profile(portal:portal)
                    default: HomeScreen(portal:portal)
                    }
                    if app.search { Finder(portal:portal) }
                    if app.expanded == nil && app.detail == nil && !app.search { Dock(portal:portal).padding(.bottom,10) }
                }
                if let shelf = app.expanded { AllMovies(shelf:shelf,portal:portal).transition(.move(edge:.trailing)) }
                if let focus = app.detail { Detail(focus:focus,portal:portal).id(focus.key).transition(.opacity) }
            }
            .blur(radius:app.preview == nil ? 0:18)
            .allowsHitTesting(app.preview == nil && !app.binding && !app.adding && app.playing == nil)
            if let focus = app.preview { Peek(focus:focus,portal:portal) }
            if app.adding { AddSource() }
            if app.binding { BindCard() }
            if let selection = app.playing {
                PlayerScreen(item:selection,store:app).id(selection.id)
                    .transition(.opacity).background(Ink.black.ignoresSafeArea())
            }
            DynamicPill().zIndex(9)
        }.frame(maxWidth:.infinity,maxHeight:.infinity).statusBarHidden(app.playing != nil)
        .onChange(of:app.playing != nil) { _,active in Orientation.movie(active) }
    }
}

private struct Dock: View {
    @EnvironmentObject private var app: Cinema
    var portal: Namespace.ID
    @Namespace private var mercury
    @State private var bounce: Int?
    let icons = ["play.rectangle.fill","square.grid.2x2.fill","person.fill"]
    let labels = ["臻映","片库","我的"]
    var body: some View {
        HStack(spacing:12) {
            HStack(spacing:0) {
                ForEach(0..<3,id:\.self) { i in
                    Button {
                        Motion.snappyPop.fire()
                        withAnimation(Motion.pop) { app.tab = i; bounce = i; app.sunk = false }
                        Task { try? await Task.sleep(for:.milliseconds(150)); withAnimation(Motion.pop) { bounce = nil } }
                    } label: {
                        VStack(spacing:3) {
                            Image(systemName:icons[i]).font(.system(size:19)).scaleEffect(bounce == i ? 1.15:1)
                            Text(labels[i]).font(Ink.badge)
                        }.frame(maxWidth:.infinity).frame(height:50)
                            .foregroundStyle(app.tab == i ? Ink.primary:Ink.secondary)
                            .background {
                                if app.tab == i { Capsule().fill(.white.opacity(0.14)).matchedGeometryEffect(id:"tab",in:mercury) }
                            }.contentShape(Capsule())
                    }
                }
            }.padding(5).frame(width:228,height:60).bubble()
            Button {
                Motion.liquidMorph.fire()
                withAnimation(Motion.liquid) { app.search = true }
            } label: {
                Image(systemName:"magnifyingglass").font(.system(size:23,weight:.medium))
                    .frame(width:60,height:60).bubble().matchedGeometryEffect(id:"search",in:portal)
            }.accessibilityLabel("聚合搜索")
        }.shadow(color:.black.opacity(0.45),radius:24,y:12)
            .scaleEffect(app.sunk ? 0.95:1).offset(y:app.sunk ? 6:0).opacity(app.sunk ? 0.85:1)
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
            Artwork(movie:movie).frame(width:116,height:174).continuous(16)
                .posterSource(key,portal,hidden:app.preview?.key == key || app.detail?.key == key)
                .overlay(alignment:.bottomTrailing) {
                    if movie.localID != nil { Tag("私库",Ink.green).padding(7) }
                    else if let s = movie.best_spec, s.verified {
                        Tag((s.hdr?.contains("Dolby") == true || s.hdr?.contains("DV") == true) ? "4K DV":"4K").padding(7)
                    }
                }
            Text(movie.title).font(Ink.card).lineLimit(1).frame(width:116,height:18,alignment:.leading)
        }.contentShape(Rectangle())
            .gesture(LongPressGesture(minimumDuration:0.28).exclusively(before:TapGesture()).onEnded { result in
                switch result {
                case .first: app.show(movie,key,hold:true)
                case .second: app.show(movie,key)
                }
            })
            .accessibilityElement(children:.combine).accessibilityAddTraits(.isButton)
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
private struct HomeScreen: View {
    @EnvironmentObject var app: Cinema
    let portal: Namespace.ID
    @State private var page = 0
    private var heroes: [Movie] { app.home.hero_banners.isEmpty ? Array(app.home.shelves.flatMap(\.items).prefix(5)) : app.home.hero_banners }
    var body: some View {
        GeometryReader { geo in
            let height = (geo.size.height+geo.safeAreaInsets.top+geo.safeAreaInsets.bottom)*Tokens.heroRatio
            ScrollView {
                LazyVStack(spacing:24) {
                    if heroes.isEmpty { empty.frame(height:height) }
                    else {
                        TabView(selection:$page) {
                            ForEach(heroes.indices,id:\.self) { i in
                                Hero(movie:heroes[i],index:i,count:heroes.count,portal:portal).tag(i)
                            }
                        }.tabViewStyle(.page(indexDisplayMode:.never)).frame(height:height)
                    }
                    ContinueRail(portal:portal)
                    ForEach(app.home.shelves) { shelf in Rail(shelf:shelf,portal:portal) }
                }.padding(.bottom,108)
            }.scrollIndicators(.hidden).ignoresSafeArea(edges:.top)
                .simultaneousGesture(DragGesture(minimumDistance:14).onChanged { v in
                    if abs(v.translation.height) > abs(v.translation.width) { app.scroll(v.velocity.height < -150) }
                })
        }.task(id:heroes.map(\.id)) {
            page = 0
            while !Task.isCancelled && heroes.count > 1 {
                try? await Task.sleep(for:.seconds(7))
                guard !Task.isCancelled else { return }
                if app.detail == nil && app.preview == nil && app.playing == nil && !app.search {
                    withAnimation(Motion.stage) { page = (page+1)%max(heroes.count,1) }
                }
            }
        }
    }
    private var empty: some View {
        ZStack {
            RadialGradient(colors:[Ink.cyan.opacity(0.20),Ink.black],center:.center,startRadius:0,endRadius:240)
            VStack(spacing:16) {
                Image(systemName:"triangle").font(.system(size:80,weight:.ultraLight)).foregroundStyle(Ink.prism)
                Text("PRISM  4K").tracking(6).font(Ink.section)
                if app.loading { ProgressView() }
                else {
                    Text(app.offline ? "未连接影片服务 · 可在「我的」中配置" : "暂无通过验片的内容").font(Ink.card).foregroundStyle(Ink.secondary)
                    Button("打开私人片库") { app.tab = 1 }.padding().bubble()
                    Button("重新载入") { Task { await app.refresh() } }.font(Ink.card).foregroundStyle(Ink.cyan)
                }
            }
        }
    }
}
private struct Hero: View {
    @EnvironmentObject var app: Cinema
    let movie: Movie
    let index: Int
    let count: Int
    let portal: Namespace.ID
    var key: String { "hero"+movie.id }
    var body: some View {
        ZStack(alignment:.bottom) {
            Artwork(movie:movie,wide:true,aura:true)
                .visualEffect { content, geo in content.offset(y:max(-80,-geo.frame(in:.global).minY*0.22)) }
                .posterSource(key,portal,hidden:app.preview?.key == key || app.detail?.key == key)
                .onTapGesture { app.show(movie,key) }
                .onLongPressGesture(minimumDuration:0.28) { app.show(movie,key,hold:true) }
            LinearGradient(colors:[.clear,Ink.black.opacity(0.62),Ink.black],startPoint:.top,endPoint:.bottom).frame(height:140).allowsHitTesting(false)
            VStack(spacing:12) {
                if let logo = movie.logo_url, let url = URL(string:logo), url.scheme == "https" || URL(string:app.api.base)?.sameOrigin(url) == true {
                    AsyncImage(url:url) { phase in
                        if let image = phase.image { image.resizable().scaledToFit() } else { title }
                    }.frame(height:64)
                } else { title }
                Specs(movie:movie)
                Text(movie.subtitle).font(Ink.card).foregroundStyle(Ink.secondary)
                HStack(spacing:12) {
                    Button { app.play(movie) } label: { Label("立即 4K 臻映",systemImage:"play.fill").cta() }
                    Button { app.favorite(movie) } label: {
                        Label("追看",systemImage:app.favorites.contains(movie.id) ? "checkmark":"plus")
                            .font(Ink.card).padding(.horizontal,20).frame(height:50).bubble()
                    }
                }
                HStack(spacing:6) { ForEach(0..<count,id:\.self) { i in
                    Capsule().fill(i == index ? Ink.primary:Ink.dim).frame(width:i == index ? 16:4,height:4)
                } }.padding(.top,4)
            }.padding(.horizontal,20).padding(.bottom,8).shadow(radius:12)
        }
    }
    var title: some View { Text(movie.title).font(Ink.hero).tracking(-0.6).frame(minHeight:34).onTapGesture { app.show(movie,key) } }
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
            Artwork(movie:movie,wide:true).frame(width:240,height:135)
                .overlay(alignment:.bottom) {
                    VStack(spacing:8) {
                        Text("\(movie.title) · 剩余 \(minutes) 分钟").font(Ink.card).lineLimit(1)
                        LineProgress(fraction:latest?.fraction ?? 0)
                    }.padding(10).background(.black.opacity(0.48))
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
    @FocusState private var editing: Bool
    var body: some View {
        VStack(spacing:24) {
            HStack {
                Image(systemName:"magnifyingglass")
                TextField("搜索私库与免费 4K",text:$query).focused($editing)
                Button { withAnimation(Motion.liquid) { app.search = false } } label: { Image(systemName:"xmark.circle.fill") }
            }.padding(.horizontal,20).frame(height:52).bubble().matchedGeometryEffect(id:"search",in:portal).padding(.horizontal,20)
            ScrollView {
                VStack(spacing:24) {
                    let privateHits = app.wall.filter { $0.title.localizedCaseInsensitiveContains(query) }
                    Rail(shelf:Shelf(id:"mine",title:"私库",items:privateHits),portal:portal)
                    Rail(shelf:Shelf(id:"free",title:"免费 4K",items:remote),portal:portal)
                    if !query.isEmpty && privateHits.isEmpty && remote.isEmpty {
                        Text("暂未找到匹配影片").font(Ink.card).foregroundStyle(Ink.secondary)
                    }
                }
            }
        }.padding(.top,8).background(Ink.black.ignoresSafeArea())
            .onAppear { editing = true }
            .task(id:query) {
                remote = []
                let q = query.trimmingCharacters(in:.whitespacesAndNewlines)
                guard !q.isEmpty else { return }
                do {
                    try await Task.sleep(for:.milliseconds(240))
                    let hits = try await app.api.search(q)
                    try Task.checkCancellation()
                    remote = hits
                } catch { }
            }
    }
}
