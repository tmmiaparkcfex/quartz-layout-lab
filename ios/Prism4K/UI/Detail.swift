import SwiftUI

struct Peek: View {
    @EnvironmentObject var app: Cinema
    let focus: FocusCard
    let portal: Namespace.ID
    @State var pulse = false
    var movie: Movie { focus.movie }
    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width*0.88
            ZStack {
                Color(rgb:0x040508).opacity(0.32).ignoresSafeArea().onTapGesture { withAnimation(Motion.stage) { app.preview = nil } }
                VStack(spacing:12) {
                    VStack(alignment:.leading,spacing:12) {
                        Artwork(movie:movie,wide:true,aura:true).frame(height:min(230,width*0.5625))
                            .matchedGeometryEffect(id:focus.key,in:portal)
                        Text(movie.title).font(Ink.section).padding(.horizontal,20)
                        if let spec = movie.best_spec {
                            Text(spec.summary).font(Ink.mono).foregroundStyle(Ink.cyan).padding(.horizontal,20)
                        }
                    }.padding(.bottom,20).pane(30)
                        .background {
                            Artwork(movie:movie,wide:true,aura:true).blur(radius:56).opacity(pulse ? 0.38:0.18)
                        }
                        .rotation3DEffect(.degrees(pulse ? 0:7),axis:(x:1,y:0,z:0))
                        .onAppear { withAnimation(.easeInOut(duration:1.6).repeatForever()) { pulse = true } }
                    ForEach(0..<3,id:\.self) { i in
                        Button {
                            switch i {
                            case 0: app.play(movie)
                            case 1: app.favorite(movie)
                            default: app.show(movie,focus.key)
                            }
                        } label: {
                            let saved = app.favorites.contains(movie.id)
                            Label([app.needsSource(movie) ? "选择播放来源":"立即播放",saved ? "移出片单":"加入片单","查看全部信息"][i],
                                  systemImage:["play.fill","star.fill","info.circle"][i])
                                .font(Ink.card).frame(maxWidth:.infinity).frame(height:48).bubble()
                        }.rise(i,0.04)
                    }
                }.frame(width:width).transition(.scale(scale:0.8).combined(with:.opacity))
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
        }
    }
}

struct Detail: View {
    @EnvironmentObject var app: Cinema
    let focus: FocusCard
    let portal: Namespace.ID
    @State private var full: Movie?
    @State private var info = false
    @State private var season: Int?
    @State private var choosing = false
    @State private var overviewExpanded = false
    @State private var matchSheet = false
    @State private var term = ""
    @State private var matches = [Movie]()
    private var m: Movie {
        if let full { return full }
        if focus.movie.seriesKey != nil { return focus.movie }
        return app.libraryEntry(for:focus.movie.id)?.movie ?? focus.movie
    }
    private var summary: String {
        var parts = [m.title,m.subtitle]
        if m.localID == nil, let overview = m.overview { parts.append(String(overview.prefix(180))) }
        if let poster = m.poster_url, let u = URL(string:poster), u.scheme == "https", u.host == "image.tmdb.org", u.query == nil { parts.append(poster) }
        return parts.filter { !$0.isEmpty }.joined(separator:"\n")
    }
    private var current: Season? { m.seasons?.first { $0.number == season } ?? m.seasons?.first }
    private var progress: History? { app.resume(m).flatMap { app.history[$0.id] } }
    var body: some View {
        ZStack(alignment:.top) {
            ScrollView {
                VStack(alignment:.leading,spacing:20) {
                    Artwork(movie:m,wide:true,aura:true).frame(height:400)
                        .matchedGeometryEffect(id:focus.key,in:portal)
                        .overlay(alignment:.top) {
                            LinearGradient(colors:[Ink.black.opacity(0.62),.clear],startPoint:.top,endPoint:.bottom)
                                .frame(height:104).allowsHitTesting(false)
                        }
                        .overlay(alignment:.bottom) {
                            LinearGradient(colors:[.clear,Ink.black],startPoint:.top,endPoint:.bottom).frame(height:140)
                        }
                    VStack(alignment:.leading,spacing:14) {
                        TitleLogo(movie:m).frame(minHeight:34).rise(0)
                        if let source = m.displaySource { Tag(source) }
                        if !m.subtitle.isEmpty { Text(m.subtitle).font(Ink.card).foregroundStyle(Ink.secondary).rise(1) }
                        let writerText = m.writers?.prefix(2).joined(separator:" / ").nonEmpty
                        let creditsLine = [
                            m.director.map { "导演 · \($0)" },
                            writerText.map { "编剧 · \($0)" },
                            m.runtime.map { "\($0) 分钟" }
                        ].compactMap { $0 }.joined(separator:"   ")
                        if !creditsLine.isEmpty {
                            Text(creditsLine).font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.72))
                                .fixedSize(horizontal:false,vertical:true).rise(1)
                        }
                        if let spec = m.best_spec {
                            Button {
                                Motion.snappyPop.fire()
                                withAnimation(Motion.pop) { info.toggle() }
                            } label: {
                                HStack { Specs(movie:m); Text("技术参数").font(.caption); Image(systemName:"info.circle").font(Ink.mono) }
                            }.accessibilityIdentifier("technicalSpecs").rise(2)
                            if info {
                                Text(spec.summary).font(Ink.mono)
                                    .padding(16).pane(18).transition(.scale(scale:0.86,anchor:.topLeading).combined(with:.opacity))
                            }
                        }
                        CrystalPlayButton(title: app.needsSource(m) ? "选择播放来源" : progress.map { "继续播放 · "+clockText($0.time) } ?? "立即播放") {
                            if app.serverSeries(m.id), let current, let first = current.episodes.first {
                                let saved = app.resume(m)
                                let chosen = saved?.season == current.number ? saved?.episode : nil
                                app.play(m,selection:Selection(movie:m,season:current.number,episode:chosen ?? first))
                            } else { app.play(m) }
                        }.accessibilityIdentifier("detailPlay").rise(3)
                        if let overview = m.overview?.nonEmpty {
                            VStack(alignment:.leading,spacing:8) {
                                Text(overview).font(Ink.card)
                                    .lineSpacing(5).foregroundStyle(Ink.secondary)
                                    .lineLimit(overviewExpanded ? nil:5)
                                    .fixedSize(horizontal:false,vertical:true)
                                if overview.count > 86 {
                                    Button { withAnimation(Motion.pop) { overviewExpanded.toggle() } } label: {
                                        HStack(spacing:4) {
                                            Text(overviewExpanded ? "收起简介":"展开完整剧情")
                                            Image(systemName:"chevron.down").rotationEffect(.degrees(overviewExpanded ? 180:0))
                                        }.font(.caption.bold()).foregroundStyle(Ink.cyan)
                                    }.accessibilityIdentifier("overviewToggle")
                                }
                            }.rise(4)
                        }
                    }.padding(.horizontal,20).padding(.top,-64)
                    if let current { episodes(current) }
                    if let people = m.cast, !people.isEmpty {
                        Text("演职员").font(Ink.section).padding(.horizontal,20)
                        ScrollView(.horizontal) {
                            LazyHStack(spacing:16) {
                                ForEach(people.indices,id:\.self) { i in
                                    let person = people[i]
                                    VStack {
                                        if let address = person.profile_url {
                                            Artwork(movie:m,overrideURL:address,alignTop:true).frame(width:72,height:72).clipShape(Circle())
                                        } else { Image(systemName:"person").iconButton(72) }
                                        Text(person.name).font(Ink.card).lineLimit(1).minimumScaleFactor(0.68)
                                        if let role = person.character { Text(role).font(.caption2).foregroundStyle(Ink.secondary).lineLimit(1) }
                                    }.frame(width:88)
                                }
                            }.padding(.horizontal,20)
                        }.scrollDismissesKeyboard(.interactively).scrollIndicators(.hidden)
                    }
                    let similar = (m.recommendations ?? m.similar)?.filter(\.eligible) ?? []
                    Rail(shelf:Shelf(id:"similar",title:"相关推荐",items:similar),portal:portal)
                }.padding(.bottom,80)
            }.scrollDismissesKeyboard(.interactively).ignoresSafeArea(edges:[.top,.bottom])
            .background {
                ZStack {
                    Ink.black
                    FluidBackdrop(colors: ArtworkCache.shared.palette(for: m))
                }.ignoresSafeArea()
            }
            HStack(spacing:12) {
                Button {
                    Motion.cinemaStage.fire()
                    withAnimation(Motion.stage) { app.detail = nil }
                } label: { Image(systemName:"chevron.left").iconButton() }.accessibilityIdentifier("detailBack")
                Spacer()
                Button { app.favorite(m) } label: { Image(systemName:app.favorites.contains(m.id) ? "star.fill":"star").iconButton() }
                if m.localID != nil && m.seriesKey == nil {
                    Button { term = m.title; matchSheet = true } label: { Image(systemName:"magnifyingglass").iconButton() }.accessibilityLabel("手动匹配资料")
                }
                ShareLink(item:summary) { Image(systemName:"square.and.arrow.up").iconButton() }
            }.padding(.horizontal,20).padding(.top,8)
        }.onAppear { app.backdropMovie = m }
        .sheet(isPresented:$matchSheet) {
            NavigationStack {
                List(matches) { candidate in
                    Button(candidate.title + " · " + candidate.subtitle) {
                        guard var entry = app.library[m.id] else { return }
                        var card = candidate
                        card.localID = m.localID
                        card.fileSeason = m.fileSeason; card.fileEpisode = m.fileEpisode
                        entry.movie = card; entry.artHeaders = [:]
                        app.library[m.id] = entry; full = card; matchSheet = false
                    }
                }.searchable(text:$term,prompt:"片名").navigationTitle("手动匹配")
                .task(id:term) {
                    try? await Task.sleep(for:.milliseconds(300))
                    guard !Task.isCancelled, !term.isEmpty else { return }
                    let found = (try? await app.scraper.search(term)) ?? []
                    guard !Task.isCancelled else { return }
                    matches = found.isEmpty ? BuiltInSeedCatalog.films.filter { $0.title.localizedCaseInsensitiveContains(term) }:found
                }
            }
        }
        .task(id:focus.key) {
            let original = focus.movie
            if original.referenceOnly || app.serverSeries(original.id) { return }
            if original.localID == nil && (original.cast == nil || original.overview == nil) {
                if let detail = try? await app.scraper.detail(original) { full = detail }
            } else { season = original.fileSeason }
            app.preheat(m)
        }.task(id:season) {
            if app.serverSeries(focus.movie.id) {
                do {
                    let updated = try await app.loadSeason(focus.movie.id,number:season)
                    try Task.checkCancellation()
                    full = updated
                    if season == nil { season = app.resume(updated)?.season ?? updated.seasons?.first(where:{ !$0.episodes.isEmpty })?.number }
                } catch { if !Task.isCancelled { app.notice("未能加载剧集，请检查连接或权限") } }
                return
            }
            if let season, current?.episodes.isEmpty == true, var result = try? await app.scraper.detail(m,season:season) {
                result.localID = m.localID
                result.fileSeason = m.fileSeason
                result.fileEpisode = m.fileEpisode
                full = result
            }
        }
    }

    func episodes(_ current: Season) -> some View {
        VStack(alignment:.leading,spacing:12) {
            Button { withAnimation(Motion.pop) { choosing.toggle() } } label: {
                Label("第 \(current.number) 季",systemImage:"chevron.down").font(Ink.card).padding(12).bubble()
            }.padding(.horizontal,20)
            if choosing {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(m.seasons ?? [],id:\.number) { s in
                            Button("第 \(s.number) 季") { season = s.number; choosing = false }.padding(12).bubble()
                        }
                    }.padding(.horizontal,20)
                }.scrollDismissesKeyboard(.interactively).transition(.scale(scale:0.9,anchor:.topLeading))
            }
            ScrollView(.horizontal) {
                LazyHStack(alignment:.top,spacing:12) {
                    ForEach(current.episodes,id:\.number) { ep in
                        let item = Selection(movie:m,season:current.number,episode:ep)
                        Button { app.play(m,selection:item) } label: {
                            VStack(alignment:.leading) {
                                Artwork(movie:m,wide:true,overrideURL:ep.still_url).frame(width:210,height:118)
                                    .overlay(alignment:.bottom) { LineProgress(fraction:app.history[item.id]?.fraction ?? 0) }.continuous(16)
                                Text("第 \(ep.number) 集 · \(ep.title ?? ep.name ?? "")").font(Ink.card).lineLimit(1)
                                Text(ep.overview ?? "").font(.caption).foregroundStyle(Ink.secondary).lineLimit(2)
                            }.frame(width:210)
                        }
                    }
                }.padding(.horizontal,20)
            }.scrollDismissesKeyboard(.interactively).scrollIndicators(.hidden)
        }
    }
}
