import SwiftUI

// A saturated light source behind the glass, not a row of system materials.
extension View {
    func aurora(_ light: Color,_ r: CGFloat = 20) -> some View {
        self.background {
            ZStack {
                LinearGradient(colors:[light.opacity(0.42),light.opacity(0.05),Ink.black.opacity(0.1)],
                               startPoint:.topLeading,endPoint:.bottomTrailing)
                RadialGradient(colors:[light.opacity(0.42),.clear],center:.bottomTrailing,startRadius:0,endRadius:96)
                LinearGradient(colors:[.white.opacity(0.12),.clear],startPoint:.top,endPoint:.center)
            }
        }.continuous(r).overlay {
            RoundedRectangle(cornerRadius:r,style:.continuous).strokeBorder(Ink.rim,lineWidth:0.7).allowsHitTesting(false)
        }
    }
}

private struct Lenses: View {
    @Binding var choice: Int
    static let names = ["全部","电影","剧集","动画","订阅源","直播"]
    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing:6) {
                ForEach(Self.names.indices,id:\.self) { i in
                    Button {
                        Motion.magneticTick.fire()
                        withAnimation(Motion.tick) { choice = i }
                    } label: {
                        Text(Self.names[i]).font(.system(size:13,weight:.semibold)).padding(.horizontal,12)
                            .frame(height:34).foregroundStyle(i == choice ? Ink.black:Ink.primary)
                            .background {
                                if i == choice { Capsule().fill(LinearGradient(colors:[.white,Ink.cyan],startPoint:.leading,endPoint:.trailing)) }
                                else { Capsule().fill(.white.opacity(0.065)).overlay(Capsule().strokeBorder(Ink.rim,lineWidth:0.5)) }
                            }
                    }.accessibilityIdentifier("lens\(i)")
                }
            }
        }.scrollIndicators(.hidden).scrollDismissesKeyboard(.interactively)
    }
}

extension Cinema {
    func matches(_ movie: Movie,lens: Int) -> Bool {
        let subscription = library[movie.id]?.subscription
        let isLive = subscription?.live == true
        switch lens {
        case 1: return movie.media_type == "movie" && !isLive
        case 2: return movie.media_type == "tv" && !isLive
        case 3: return movie.genres?.contains("动画") == true && !isLive
        case 4: return subscription != nil && !isLive
        case 5: return isLive
        default: return !isLive
        }
    }
    var savedMovies: [Movie] {
        var seen = Set<String>()
        return (catalogue + BuiltInSeedCatalog.films + favoriteCards).filter { favorites.contains($0.id) && seen.insert($0.id).inserted }
    }
}

struct Garage: View {
    @EnvironmentObject var app: Cinema
    let portal: Namespace.ID
    @State private var renameID: String?
    @State private var name = ""
    @State private var pages = [String:Int]()
    @State private var viewRef: MediaCatalog.ViewRef?
    @State private var busy = false
    @State private var choice = 0
    @State private var source: String?
    @State private var noticeExpanded = false
    private let colors = [Ink.cyan,Color(rgb:0xFF925F),Ink.violet,Ink.green]
    private let groups: [[Connection.Kind]] = [[.tvbox],[.emby,.plex,.jellyfin],[.smb,.dav],[.local]]
    private let names = ["TVBox 与 M3U","Emby 与 Plex","NAS 与 WebDAV","本地文件与网盘"]
    private let icons = ["antenna.radiowaves.left.and.right","play.square.stack.fill","externaldrive.connected.to.line.below.fill","folder.fill"]

    private func add(_ kinds: [Connection.Kind]? = nil) {
        app.addingKind = kinds?.count == 1 ? kinds?.first:nil
        app.addingChoices = kinds
        Motion.cinemaStage.fire()
        withAnimation(Motion.stage) { app.adding = true }
    }
    var body: some View {
        let library = app.wall
        let saved = app.savedMovies.filter { app.library[$0.id] == nil }
        let all = library + saved
        let groupsByID = Dictionary(grouping:app.library.values,by:\.source)
        let total = Set(groupsByID.keys).union(app.connections.map(\.id)).count + (saved.isEmpty ? 0:1)
        let filtered = all.filter { movie in
            let belongs = source == "saved" ? app.favorites.contains(movie.id) : (source == nil || app.library[movie.id]?.source == source)
            let inView = viewRef == nil || app.library[movie.id]?.serverView == viewRef
            return belongs && inView && app.matches(movie,lens:choice)
        }.sorted { lhs,rhs in
            guard source != nil else { return false }
            return (app.library[lhs.id]?.serverOrder ?? Int.max) < (app.library[rhs.id]?.serverOrder ?? Int.max)
        }
        ScrollView {
            VStack(alignment:.leading,spacing:18) {
                HStack {
                    VStack(alignment:.leading,spacing:5) {
                        Text("片库").font(Ink.hero)
                        Text(ViewerSettings.counts(library.count,app.liveChannels.count,total)).font(.subheadline.weight(.medium)).foregroundStyle(.white.opacity(0.8))
                    }
                    Spacer()
                    Button { add() } label: {
                        Label("添加",systemImage:"plus").font(Ink.card).padding(.horizontal,16).frame(height:42)
                            .aurora(Ink.cyan,22).iridescent().shadow(color:Ink.cyan.opacity(0.32),radius:12)
                    }.accessibilityIdentifier("addSource")
                }
                if let notice = app.importNotice {
                    VStack(alignment:.leading,spacing:8) {
                        HStack(spacing:8) {
                            Image(systemName:"checkmark.circle.fill").font(.caption).foregroundStyle(Ink.cyan)
                            Text(notice).font(.caption.weight(.semibold)).lineLimit(2)
                                .fixedSize(horizontal:false,vertical:true)
                            Spacer(minLength:4)
                            if let detail = app.importNoticeDetail, detail != notice, !detail.isEmpty {
                                Button { withAnimation(Motion.pop) { noticeExpanded.toggle() } } label: {
                                    HStack(spacing:3) {
                                        Text("详情").font(.caption.bold())
                                        Image(systemName:"chevron.down").font(.caption2).rotationEffect(.degrees(noticeExpanded ? 180:0))
                                    }.padding(.horizontal,9).frame(height:28)
                                        .background(Capsule().fill(.white.opacity(0.10)))
                                }.accessibilityIdentifier("noticeInfo")
                            }
                            Button { app.importNotice = nil; app.importNoticeDetail = nil; noticeExpanded = false } label: {
                                Image(systemName:"xmark").font(.caption.bold()).frame(width:28,height:28)
                                    .background(.white.opacity(0.08),in:Circle())
                            }.accessibilityIdentifier("noticeClose").accessibilityLabel("关闭提示")
                        }
                        if noticeExpanded, let detail = app.importNoticeDetail, detail != notice {
                            Text(detail).font(.caption2).foregroundStyle(Ink.secondary)
                                .fixedSize(horizontal:false,vertical:true).padding(.top,2)
                                .transition(.opacity.combined(with:.move(edge:.top)))
                        }
                    }.fixedSize(horizontal:false,vertical:true).padding(14).aurora(Ink.cyan,18)
                }
                ScrollView(.horizontal) {
                    HStack(spacing:10) {
                        ForEach(app.connections) { c in
                            badge(c.id,c.label,c.kind.icon,groupsByID[c.id]?.count ?? 0,app.online.contains(c.id),Ink.cyan)
                                .accessibilityIdentifier(c.kind == .tvbox ? "savedSubscription":"savedSource")
                                .contextMenu { sourceActions(c) }
                        }
                        ForEach(groupsByID.keys.filter { key in !app.connections.contains { $0.id == key } }.sorted(),id:\.self) { key in
                            badge(key,"本地文件","folder.fill",groupsByID[key]?.count ?? 0,true,Ink.cyan)
                        }
                        if !saved.isEmpty { badge("saved","我的收藏","star.fill",saved.count,true,Ink.gold) }
                        Button { add([.tvbox]) } label: {
                            VStack(alignment:.leading,spacing:7) {
                                Label("TVBox",systemImage:"antenna.radiowaves.left.and.right").font(Ink.card)
                                Text("＋ 导入订阅").font(.caption.weight(.medium)).foregroundStyle(.white.opacity(0.8))
                            }.padding(.horizontal,14).frame(height:74).aurora(Ink.violet,18)
                        }.accessibilityIdentifier("tvbox")
                    }
                }.scrollIndicators(.hidden).scrollDismissesKeyboard(.interactively)
                if let connection = app.connections.first(where:{ $0.id == source }) {
                    controls(connection,entries:groupsByID[connection.id] ?? [])
                }
                Lenses(choice:$choice)
                    .alert("来源名称",isPresented:Binding(get:{ renameID != nil },set:{ if !$0 { renameID = nil } })) {
                        TextField("名称",text:$name)
                        Button("保存") { if let id = renameID { app.rename(id,name) } }
                        Button("取消",role:.cancel) {}
                    }
                if library.isEmpty && app.connections.isEmpty && source == nil && choice == 0 { matrix }
                if choice == 5 || (choice == 0 && filtered.isEmpty && !app.liveChannels.isEmpty) {
                    if app.liveChannels.isEmpty {
                        VStack(spacing:10) {
                            Image(systemName:"antenna.radiowaves.left.and.right").font(.largeTitle).foregroundStyle(Ink.cyan)
                            Text("暂无直播频道").font(Ink.card)
                            Text("导入 M3U 或 TVBox 直播源后，会自动按频道名去重合并并按分组展示。")
                                .font(.caption).foregroundStyle(Ink.secondary).multilineTextAlignment(.center)
                        }.frame(maxWidth:.infinity).padding(.vertical,30)
                    } else {
                        LiveTVHall(channels:app.liveChannels)
                            .accessibilityIdentifier("liveTVHall")
                    }
                } else if !filtered.isEmpty { Mosaic(rows:filtered,portal:portal,scope:"library") }
                else if !library.isEmpty || !app.connections.isEmpty || choice != 0 {
                    Button { choice = 0; source = nil; add() } label: {
                        Label("此分类暂无影片 · 添加来源",systemImage:"plus.circle").font(Ink.card).padding(16).aurora(Ink.cyan)
                    }
                }
            }.padding(.horizontal,18).padding(.top,16).padding(.bottom,140)
        }.background(alignment:.top) {
            ZStack {
                if let first = all.first { Artwork(movie:first,wide:true).saturation(1.5).blur(radius:22).opacity(0.6) }
                LinearGradient(colors:[Ink.violet.opacity(0.14),.clear,Ink.black],startPoint:.top,endPoint:.bottom)
            }.frame(height:360).ignoresSafeArea().allowsHitTesting(false)
        }.scrollDismissesKeyboard(.interactively).refreshable { await app.refreshLibraries() }
    }

    @ViewBuilder private func sourceActions(_ c: Connection) -> some View {
        Button("刷新") {
            Task {
                busy = true
                defer { busy = false }
                do {
                    try await app.add(c,refresh:true)
                    pages = pages.filter { !$0.key.hasPrefix(c.id) }
                    viewRef = nil
                } catch { app.notice("刷新失败，保留现有片库") }
            }
        }
        Button("改名") { name = c.label; renameID = c.id }
        Button("移除本机连接",role:.destructive) { source = nil; viewRef = nil; app.remove(c.id) }
    }
    private func controls(_ c: Connection,entries: [LibraryEntry]) -> some View {
        let views = Set((entries.first { !$0.availableViews.isEmpty }?.availableViews ?? []) + entries.compactMap(\.serverView)).sorted { $0.name < $1.name }
        return VStack(alignment:.leading,spacing:8) {
            if !views.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        Button("全部媒体库") { viewRef = nil }.foregroundStyle(viewRef == nil ? Ink.cyan : Ink.primary)
                        ForEach(views) { ref in
                            Button(ref.name) {
                                viewRef = ref
                                if !entries.contains(where:{ $0.serverView == ref }) {
                                    Task { _ = await app.serverPage(1,source:c.id,view:ref) }
                                }
                            }.foregroundStyle(viewRef == ref ? Ink.cyan : Ink.primary)
                        }
                    }.padding(10)
                }.scrollIndicators(.hidden)
            }
            HStack(spacing:18) {
                sourceActions(c)
                if c.catalogs?.isEmpty == false || (c.isMediaServer && (views.isEmpty || viewRef != nil)) {
                    Button("下一页") {
                        let selected = viewRef, key = c.id + ":" + (viewRef?.id ?? "")
                        let page = (pages[key] ?? 1) + 1
                        busy = true
                        Task {
                            defer { busy = false }
                            let next: [Movie]
                            if c.isMediaServer { next = await app.serverPage(page,source:c.id,view:selected) }
                            else { next = await app.catalogPage(page,query:"",source:c.id) }
                            if next.isEmpty { app.notice("没有更多可用项目") } else { pages[key] = page }
                        }
                    }
                }
                if busy { ProgressView() }
            }.font(.subheadline.bold()).padding(12).aurora(Ink.cyan,16).disabled(busy)
        }
    }

    private func badge(_ id: String,_ title: String,_ icon: String,_ count: Int,_ active: Bool,_ tint: Color) -> some View {
        Button {
            withAnimation(Motion.tick) { source = source == id ? nil:id; choice = 0; viewRef = nil }
        } label: {
            VStack(alignment:.leading,spacing:7) {
                HStack(spacing:8) {
                    Image(systemName:icon).foregroundStyle(tint)
                    Text(title).lineLimit(1).font(Ink.card)
                }
                HStack(spacing:6) {
                    if active { Pulse() } else { Circle().fill(Ink.dim).frame(width:7,height:7); Text("离线") }
                    Text("\(count) 部")
                }.font(.caption.weight(.semibold))
            }.padding(.horizontal,14).frame(minWidth:110,maxWidth:168,minHeight:74,maxHeight:74,alignment:.leading)
                .aurora(tint,18).overlay(RoundedRectangle(cornerRadius:18).strokeBorder(source == id ? tint:.clear,lineWidth:1.6))
        }
    }
    private var matrix: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("接入你的影院").font(Ink.section)
            LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:12) {
                ForEach(names.indices,id:\.self) { i in
                    Button { add(groups[i]) } label: {
                        VStack(alignment:.leading,spacing:14) {
                            HStack {
                                Image(systemName:icons[i]).font(.title2).foregroundStyle(colors[i]).iconButton(46)
                                Spacer()
                                Image(systemName:"arrow.up.right").font(.caption.bold())
                            }
                            Text(names[i]).font(Ink.card).lineLimit(1).minimumScaleFactor(0.7)
                        }.padding(16).frame(height:132).aurora(colors[i],22)
                    }.accessibilityIdentifier("matrix\(i)")
                }
            }
        }
    }
}

struct Finder: View {
    @State private var subscribed = [Movie]()
    @State private var serverHits = [Movie]()
    @State private var serverPage = 1
    @State private var page = 1
    @EnvironmentObject var app: Cinema
    let portal: Namespace.ID
    @State private var query = ""
    @State private var remote = [Movie]()
    @State private var loading = false
    @State private var genre: Int?
    @State private var choice = 0
    private let genres = ["科幻","悬疑","动作","动画","纪录片","高分经典"]
    private let icons = ["sparkles","eye.fill","bolt.fill","wand.and.stars","globe.asia.australia.fill","laurel.leading"]
    private let colors = [Color(rgb:0x417BFF),Color(rgb:0xA368FF),Color(rgb:0xFF5C44),Color(rgb:0xFF62A7),Color(rgb:0x23CAAC),Color(rgb:0xF9AA3B)]
    private var term: String { query.trimmingCharacters(in:.whitespacesAndNewlines) }

    private var discoveries: [Movie] {
        var seen = Set<String>()
        let source = app.hasRealUserSource ? app.realUserMovies : (app.catalogue + BuiltInSeedCatalog.films)
        return source.filter { m in
            guard seen.insert(m.id).inserted else { return false }
            guard let genre else { return true }
            if genre == 5 { return (m.rating ?? 0) >= 8 }
            return m.genres?.contains(where:{ $0.contains(genres[genre]) }) == true
        }
    }
    private var hits: [Movie] {
        let base = app.hasRealUserSource ? Array(app.realUserMovies) : (app.catalogue + BuiltInSeedCatalog.films + app.favoriteCards)
        let local = base.filter {
            $0.title.localizedCaseInsensitiveContains(term) || $0.original_title?.localizedCaseInsensitiveContains(term) == true
        }
        var seen = Set<String>()
        let remoteHits = remote
        return (local.filter { $0.localID != nil } + remoteHits + local).filter { app.matches($0,lens:choice) && seen.insert($0.id).inserted }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            Text("搜索").font(Ink.hero).frame(maxWidth:.infinity,alignment:.leading).accessibilityIdentifier("searchTitle")
            HStack {
                Image(systemName:"magnifyingglass").foregroundStyle(Ink.cyan)
                TextField("搜索影片、剧集和订阅源",text:$query).autocorrectionDisabled().textInputAutocapitalization(.never)
                    .accessibilityIdentifier("finderField").submitLabel(.search).onSubmit { CinemaKeyboard.dismiss() }
                if loading { ProgressView() }
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName:"xmark.circle.fill").frame(width:32,height:40) }
                        .accessibilityIdentifier("clearSearch")
                }
            }.padding(.horizontal,18).frame(height:52).background(Ink.prism).bubble().iridescent()
                .shadow(color:Ink.cyan.opacity(0.2),radius:14)
            if term.isEmpty {
                ScrollView {
                    VStack(alignment:.leading,spacing:16) {
                        if let genre {
                            Button { withAnimation(Motion.tick) { self.genre = nil } } label: {
                                Label(genres[genre]+"  ·  全部题材",systemImage:"chevron.left").font(Ink.card).padding(12).aurora(colors[genre])
                            }.accessibilityIdentifier("resetGenre")
                        } else {
                            Text("按题材探索").font(Ink.section)
                            topics
                            Text("热门发现").font(Ink.section).padding(.top,4)
                        }
                        Mosaic(rows:discoveries,portal:portal,scope:"discover")
                    }.padding(.bottom,140)
                }.scrollDismissesKeyboard(.interactively)
            } else {
                Lenses(choice:$choice)
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:12) {
                        let found = hits
                    let local = found.filter { $0.localID != nil }
                    let online = found.filter { $0.localID == nil }
                    let channels = app.liveChannels.filter { $0.name.localizedCaseInsensitiveContains(term) }
                    if !local.isEmpty { Text("片库").font(Ink.section); ForEach(local) { m in result(m) } }
                    if (choice == 0 || choice == 5) && !channels.isEmpty {
                        Text("直播频道").font(Ink.section)
                        ForEach(channels) { channel in
                            Button { app.playLive(channel) } label: { Label(channel.name,systemImage:"play.tv").padding(10) }
                        }
                    }
                    if !serverHits.isEmpty && choice != 5 {
                        Text("媒体服务器").font(Ink.section)
                        ForEach(serverHits) { m in result(m) }
                        Button("媒体库下一页") {
                            Task {
                                let search = term
                                let more = await app.serverPage(serverPage+1,query:search)
                                guard term == search, !more.isEmpty else { return }
                                serverPage += 1; serverHits = more
                            }
                        }
                    }
                    if !subscribed.isEmpty && choice != 5 {
                        Text("订阅点播").font(Ink.section)
                        ForEach(subscribed) { m in result(m) }
                        Button("下一页") {
                            Task {
                                let search = term
                                let more = await app.catalogPage(page+1,query:search)
                                guard term == search, !more.isEmpty else { return }
                                page += 1; subscribed = more
                            }
                        }
                    }
                    if !online.isEmpty { Text("影片资料").font(Ink.section); ForEach(online) { m in result(m) } }
                    if found.isEmpty && channels.isEmpty && subscribed.isEmpty && serverHits.isEmpty && !loading { Text("暂无匹配影片").foregroundStyle(Ink.secondary) }
                }.padding(.bottom,144)
                }.scrollDismissesKeyboard(.interactively)
            }
        }.padding(.horizontal,18).padding(.top,16)
            .task(id:term) {
                serverHits = []; serverPage = 1; subscribed = []; page = 1; remote = []; loading = false; choice = 0; genre = nil
                let q = term
                guard !q.isEmpty else { return }

                loading = true
                try? await Task.sleep(for:.milliseconds(260))
                if Task.isCancelled { return }
                let servers = await app.serverPage(1,query:q)
                guard !Task.isCancelled, q == term else { return }
                serverHits = servers
                let matches = (try? await app.scraper.search(q)) ?? []
                guard !Task.isCancelled, q == term else { return }
                remote = matches
                let results = await app.catalogPage(1,query:q)
                guard !Task.isCancelled, q == term else { return }
                subscribed = results
                loading = false
            }
    }
    private var topics: some View {
        LazyVGrid(columns:[GridItem(.flexible(),spacing:10),GridItem(.flexible())],spacing:10) {
            ForEach(genres.indices,id:\.self) { i in
                Button { withAnimation(Motion.pop) { genre = i } } label: {
                    HStack {
                        Text(genres[i]).font(.headline)
                        Spacer()
                        Image(systemName:icons[i]).font(.system(size:30,weight:.medium))
                            .foregroundStyle(.white.opacity(0.78)).shadow(color:colors[i],radius:7)
                            .rotationEffect(.degrees(-12))
                    }.padding(.horizontal,16).frame(height:74).aurora(colors[i],19)
                }.accessibilityIdentifier("genre\(i)")
            }
        }
    }
    private func result(_ m: Movie) -> some View {
        let needsSource = app.needsSource(m)
        return HStack(spacing:12) {
            Button { app.show(m,"result"+m.id) } label: {
                HStack(spacing:14) {
                    Artwork(movie:m).frame(width:64,height:96).continuous(12)
                    VStack(alignment:.leading,spacing:6) {
                        Text(m.title).font(.headline).lineLimit(1)
                        if let rating = m.rating { Text(String(format:"★ %.1f",rating)).font(Ink.card).foregroundStyle(Ink.gold) }
                        Text([m.year.map(String.init),m.genres?.joined(separator:" / ")].compactMap { $0 }.joined(separator:" · "))
                            .font(.caption).foregroundStyle(Ink.secondary).lineLimit(1)
                        Tag(source(m))
                    }
                    Spacer(minLength:0)
                }.contentShape(Rectangle())
            }
            Button { app.play(m) } label: {
                Image(systemName:needsSource ? "plus":"play.fill").font(.callout).iconButton(40).iridescent()
            }.accessibilityLabel(needsSource ? "选择播放来源":"快播").accessibilityIdentifier("quick"+m.id)
        }.padding(10).aurora(m.localID == nil ? Ink.violet.opacity(0.54):Ink.cyan.opacity(0.6),20)
    }
    private func source(_ m: Movie) -> String {
        if app.isSubscription(m) { return app.library[m.id]?.subscription?.live == true ? "直播":"TVBox" }
        if let row = app.libraryEntry(for:m.id) { return app.connections.first { $0.id == row.source }?.label ?? "本地" }
        return m.displaySource ?? "TMDB 资料"
    }
}
