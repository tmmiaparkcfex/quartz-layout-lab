import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

struct Tuning: Codable {
    var ambilight = UserDefaults.standard.object(forKey:"ambilight") as? Bool ?? true
    var group = 0
    var scale = 1.0
    var position = 95.0
    var delay = 0.0
    var night = UserDefaults.standard.bool(forKey:"night")
    var spatial = false
    var tone = 0
    var sharp = false
    var deband = false
    var anime = false
    var fit = 0
}

struct ControlPanel: View {
    @State private var importSubtitle = false
    @ObservedObject var player: Playback
    let kind: Panel
    @Binding var zoom: CGFloat
    var close: () -> Void

    var body: some View {
        if kind == .episodes { EpisodeDrawer(player:player,close:close) }
        else {
            VStack(alignment:.leading,spacing:8) {
                HStack {
                    Text(kind.rawValue).font(Ink.section)
                    Spacer()
                    Image(systemName:"chevron.up.chevron.down").font(.caption).foregroundStyle(Ink.secondary)
                        .accessibilityLabel("上下滚动查看更多参数")
                    Button(action:close) { Image(systemName:"xmark").iconButton(32) }
                        .accessibilityLabel("收起面板").accessibilityIdentifier("panelClose")
                }
                ScrollView {
                    VStack(alignment:.leading,spacing:8) {
                        switch kind {
                        case .subtitles: subtitles
                        case .audio: audio
                        case .video:
                            if player.native == nil { video }
                            Text("播放速度"); speed
                            if !player.showLive {
                                Text("片头 · \(Int(player.introSeconds)) 秒")
                                CrystalSlider(value:$player.introSeconds,in:0...240,step:5)
                                Text("片尾 · \(Int(player.outroSeconds)) 秒")
                                CrystalSlider(value:$player.outroSeconds,in:0...300,step:5)
                                Text("按剧保存。0 秒使用服务端章节；需启用跳片头。").font(.caption)
                            }
                        case .comments: CommentPanel(player:player)
                        case .episodes: EmptyView()
                        }
                    }.padding(.trailing,5).frame(maxWidth:.infinity,alignment:.leading)
                }.scrollIndicators(.visible).scrollIndicatorsFlash(onAppear:true)
                    .scrollDismissesKeyboard(.interactively).accessibilityIdentifier("panelScroll")
            }.font(Ink.card).padding(12).tint(Ink.cyan)
        }
    }
    @ViewBuilder var subtitles: some View {
        Button("从文件导入 ASS / SRT") { importSubtitle = true }
            .fileImporter(isPresented:$importSubtitle,allowedContentTypes:[.data]) { result in
                if case .success(let url) = result { player.attach(url) }
            }
        ForEach(player.captions.indices,id:\.self) { index in
            let track = player.captions[index]
            Button("服务器字幕 · " + track.label) { player.attach(track.url,headers:track.headers) }
        }
        Switcher(choices:["字幕轨道","在线匹配"],index:$player.tuning.group)
        Group {
            if player.tuning.group == 1 {
                Button("重新匹配并挂载") { player.refreshSubtitles() }.padding(10).bubble()
                if !player.cloudStatus.isEmpty {
                    Text(player.cloudStatus).font(.caption).foregroundStyle(Ink.secondary).lineLimit(2)
                }
            } else { tracks(false) }
            HStack { Text("字号"); CrystalSlider(value:$player.tuning.scale,in:0.5...2,step:0.05) }
                .onChange(of:player.tuning.scale) { _,x in player.set("sub-scale",String(x)) }
            HStack { Text("位置"); CrystalSlider(value:$player.tuning.position,in:5...100,step:1) }
                .onChange(of:player.tuning.position) { _,x in player.set("sub-pos",String(Int(x))) }
            HStack {
                Button("−0.5s") { player.tuning.delay -= 0.5 }.padding(8).bubble()
                Spacer()
                Text(String(format:"%+.1f s",player.tuning.delay)).font(Ink.mono)
                Spacer()
                Button("+0.5s") { player.tuning.delay += 0.5 }.padding(8).bubble()
            }.onChange(of:player.tuning.delay) { _,x in player.set("sub-delay",String(x)) }
        }
    }
    @ViewBuilder func tracks(_ audio: Bool) -> some View {
        let rows = player.frame.tracks.filter { $0.audio == audio }
        if rows.isEmpty { Text(audio ? "无可选音轨":"无内封字幕").foregroundStyle(Ink.secondary) }
        else {
            ScrollView(.horizontal) {
                HStack {
                    if !audio { Button("关闭") { player.set("sid","no") }.padding(9).bubble() }
                    ForEach(rows) { row in
                        let selected = row.id == (audio ? player.frame.aid : player.frame.sid)
                        Button { player.set(audio ? "aid":"sid",String(row.id)) } label: {
                            HStack {
                                if selected { Image(systemName:"checkmark.circle.fill").foregroundStyle(Ink.green) }
                                Text(row.label).lineLimit(1)
                            }.font(.caption.bold()).padding(9).bubble()
                        }
                    }
                }
            }.scrollDismissesKeyboard(.interactively).scrollIndicators(.hidden)
        }
    }
    @ViewBuilder var audio: some View {
        tracks(true)
        CrystalToggle("深夜人声增强（DRC）",isOn:$player.tuning.night)
            .shadow(color:player.tuning.night ? Ink.gold.opacity(0.3):.clear,radius:6)
            .onChange(of:player.tuning.night) { _,enabled in UserDefaults.standard.set(enabled,forKey:"night"); player.night(enabled) }
        CrystalToggle("空间音频 · 系统多声道",isOn:$player.tuning.spatial)
            .onChange(of:player.tuning.spatial) { _,enabled in
                do {
                    try AVAudioSession.sharedInstance().setSupportsMultichannelContent(enabled)
                    player.set("audio-channels",enabled ? "auto":"auto-safe")
                } catch { player.store.notice("音频设备不支持多声道") }
            }
        Text("人声均衡 + 兼容音轨动态压缩。空间效果由设备与系统决定。").font(.caption).foregroundStyle(Ink.secondary)
    }
    @ViewBuilder var video: some View {
        Switcher(choices:["影院原色","通透鲜艳","暗室护眼"],index:$player.tuning.tone)
            .onChange(of:player.tuning.tone) { _,index in
                player.set("tone-mapping",["auto","mobius","bt.2390"][index])
                player.set("saturation",["0","12","-6"][index])
                player.set("brightness",["0","4","-8"][index])
            }
        CrystalToggle("屏幕溢光",isOn:$player.tuning.ambilight)
            .onChange(of:player.tuning.ambilight) { _,on in UserDefaults.standard.set(on,forKey:"ambilight") }
        CrystalToggle("锐化",isOn:$player.tuning.sharp)
            .onChange(of:player.tuning.sharp) { _,on in player.set("sharpen",on ? "0.7":"0") }
        CrystalToggle("去色带修复",isOn:$player.tuning.deband)
            .onChange(of:player.tuning.deband) { _,on in player.set("deband",on ? "yes":"no") }
        CrystalToggle("Anime4K 动漫超分",isOn:$player.tuning.anime)
            .onChange(of:player.tuning.anime) { _,on in
                guard let path = Bundle.main.path(forResource:"Anime4K",ofType:"glsl") else {
                    player.store.notice("未找到 Anime4K 着色器"); return
                }
                player.set("glsl-shaders",on ? path:"")
            }
        Switcher(choices:["原始比例","智能微铺满","铺满全屏"],index:$player.tuning.fit)
            .onChange(of:player.tuning.fit) { _,index in
                withAnimation(Motion.pop) { zoom = 1 }
                player.set("panscan",["0","0.42","1"][index])
            }
    }
    var speed: some View {
        LazyVGrid(columns:Array(repeating:GridItem(.flexible()),count:3)) {
            ForEach([0.5,0.75,1,1.25,1.5,1.75,2,2.5,3],id:\.self) { x in
                Button { Motion.magneticTick.fire(); player.rate(x) } label: {
                    Text(String(format:"%gx",x)).font(Ink.mono).foregroundStyle(player.speed == x ? Ink.cyan:Ink.primary)
                        .frame(maxWidth:.infinity).frame(height:40).bubble()
                }
            }
        }
    }
}

struct EpisodeDrawer: View {
    @ObservedObject var player: Playback
    var close: ()->Void
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text("选集").font(Ink.section)
                Spacer()
                Button(action:close) { Image(systemName:"xmark").iconButton(32) }
            }
            ScrollView {
                LazyVStack(spacing:14) {
                    if player.item.parts.isEmpty {
                        Text(player.item.movie.title).font(Ink.card)
                        if player.frame.chapters.isEmpty { Text("本片无分集和章节").font(.caption) }
                        ForEach(player.frame.chapters) { chapter in
                            Button { player.seek(chapter.id); close() } label: {
                                HStack { Text(chapter.name); Spacer(); Text(clockText(chapter.id)).font(Ink.mono) }.padding(10).pane(14)
                            }
                        }
                    }
                    ForEach(player.item.parts) { part in
                        Button {
                            close()
                            if part.id != player.item.id { player.store.switchPart(part) }
                        } label: {
                            HStack {
                                let now = part.id == player.item.id
                                Artwork(movie:part.movie,wide:true,overrideURL:part.episode?.still_url)
                                    .frame(width:112,height:63).continuous(12)
                                VStack(alignment:.leading,spacing:8) {
                                    HStack {
                                        if now { Pulse() }
                                        Text("S\(part.season ?? 1) · 第 \(part.episode?.number ?? 1) 集").font(Ink.mono)
                                    }
                                    Text(part.episode?.title ?? part.episode?.name ?? "").font(Ink.card).lineLimit(1)
                                    let fraction = now ? player.frame.position/max(1,player.frame.duration) : (player.store.history[part.id]?.fraction ?? 0)
                                    LineProgress(fraction:fraction)
                                }
                            }
                        }
                    }
                }
            }.scrollDismissesKeyboard(.interactively).scrollIndicators(.visible)
        }.padding(12)
    }
}


private struct CommentPanel: View {
    @ObservedObject var player: Playback
    @State private var title = ""
    @State private var season = ""
    @State private var episode = ""
    @State private var edit = false
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            CrystalToggle("在线彩色弹幕",isOn:$player.commentsConfig.enabled)
                .onChange(of:player.commentsConfig.enabled) { _,on in
                    UserDefaults.standard.set(on,forKey:"comments.enabled")
                    if !on { player.cancelComments() }
                    else if player.comments.isEmpty { player.match() }
                }
            ViewThatFits(in:.horizontal) {
                HStack(spacing:8) { status.fixedSize(); Spacer(minLength:0); rematch.fixedSize() }
                VStack(alignment:.leading,spacing:8) { status; rematch }
            }
            if player.commentPicks.count >= 2 { platformStrip }
            if edit { remoteSearch }
            Switcher(choices:["25%","50%","75%","全屏"],index:$player.commentsConfig.area)
            row("透明度",$player.commentsConfig.opacity,0.1...1,0.05)
            row("字号",$player.commentsConfig.size,14...36,1)
            row("速度",$player.commentsConfig.speed,0.5...3,0.1)
            offset
            CrystalToggle("屏蔽顶部",isOn:$player.commentsConfig.blockTop)
            CrystalToggle("屏蔽底部",isOn:$player.commentsConfig.blockBottom).accessibilityIdentifier("blockBottom")
        }.onAppear {
            title = player.item.movie.title
            season = player.item.season.map(String.init) ?? ""
            episode = player.item.episode.map { String($0.number) } ?? ""
        }
    }
    private var platformStrip: some View {
        ScrollView(.horizontal,showsIndicators:false) {
            HStack(spacing:8) {
                ForEach(player.commentPicks,id:\.self) { pick in
                    let current = player.selectedPick == pick
                    Button { player.selectComment(pick) } label: {
                        Text(pick.platform).font(.caption.bold()).lineLimit(1)
                            .foregroundStyle(current ? Color.black : Ink.primary)
                            .padding(.horizontal,13).frame(height:34)
                            .background(current ? Ink.cyan : Color.white.opacity(0.12),in:Capsule())
                    }.buttonStyle(.plain).accessibilityAddTraits(current ? .isSelected : [])
                }
            }
        }.accessibilityIdentifier("commentPlatforms")
    }
    private var remoteSearch: some View {
        VStack(alignment:.leading,spacing:8) {
            TextField("片名",text:$title).padding(8).pane(12).submitLabel(.search).onSubmit(search)
            HStack {
                TextField("季",text:$season).keyboardType(.numberPad)
                TextField("集",text:$episode).keyboardType(.numberPad)
                Button("搜索",action:search).padding(10).bubble()
            }
            if !player.searchStatus.isEmpty {
                Text(player.searchStatus).font(.caption).foregroundStyle(Ink.secondary)
            }
            ForEach(Array(player.searchResults.prefix(6)),id:\.self) { pick in
                Button {
                    player.selectComment(pick,manual:true)
                    edit = false
                } label: {
                    HStack {
                        Text(pick.title).lineLimit(2).multilineTextAlignment(.leading)
                        Spacer()
                        Text(pick.platform).foregroundStyle(Ink.cyan).fixedSize()
                    }.font(.caption).padding(9).pane(12)
                }.buttonStyle(.plain)
            }
        }
        .onChange(of:[title,season,episode]) { _,_ in player.cancelSearch() }
        .onDisappear { player.cancelSearch() }
    }
    private func search() {
        guard let name = title.nonEmpty, name.count <= 180,
              season.isEmpty || (0...999).contains(Int(season) ?? -1),
              episode.isEmpty || (1...99999).contains(Int(episode) ?? -1) else {
            player.store.notice("请核对片名和季集号")
            return
        }
        player.searchComments(MediaKey(title:name,season:Int(season),episode:Int(episode)))
    }
    private var offset: some View {
        VStack(spacing:5) {
            HStack(spacing:6) {
                Text("偏移")
                Spacer(minLength:0)
                Button("−0.5s") { player.commentsConfig.offset = max(-20,player.commentsConfig.offset-0.5) }
                    .padding(6).bubble()
                Text(String(format:"%+.2f",player.commentsConfig.offset)).font(Ink.mono)
                Button("+0.5s") { player.commentsConfig.offset = min(20,player.commentsConfig.offset+0.5) }
                    .padding(6).bubble()
            }.font(.caption)
            CrystalSlider(value:$player.commentsConfig.offset,in:-20...20,step:0.25)
        }
    }
    private var status: some View {
        Text("\(player.comments.count) 条 · "+player.commentStatus).font(.caption).foregroundStyle(Ink.cyan)
    }
    private var rematch: some View {
        Button { edit.toggle() } label: { Label("手动重匹配",systemImage:"arrow.clockwise").padding(10).bubble() }
    }
    func row(_ name: String,_ value: Binding<Double>,_ bounds: ClosedRange<Double>,_ step: Double) -> some View {
        VStack(spacing:5) {
            HStack { Text(name); Spacer(); Text(String(format:"%.2f",value.wrappedValue)).font(Ink.mono) }
            CrystalSlider(value:value,in:bounds,step:step)
        }
    }
}
