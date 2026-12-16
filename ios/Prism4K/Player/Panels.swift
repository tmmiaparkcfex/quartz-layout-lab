import SwiftUI
import AVFoundation

struct Tuning {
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
    @ObservedObject var player: Playback
    let kind: Panel
    @Binding var zoom: CGFloat

    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:12) {
                Text(kind.rawValue).font(Ink.section)
                switch kind {
                case .subtitles: subtitles
                case .audio: audio
                case .video: video
                case .speed: speed
                case .episodes: EmptyView()
                }
            }.font(Ink.card).padding(16)
        }.scrollIndicators(.hidden).tint(Ink.cyan)
    }
    @ViewBuilder var subtitles: some View {
        Switcher(choices:["内封字幕","云端双语","AI 补译"],index:$player.tuning.group)
        if player.tuning.group == 2 {
            Text("AI 补译尚未接通").foregroundStyle(Ink.secondary)
        } else {
            if player.tuning.group == 1 {
                cloudList.task { await player.searchSubtitles() }
            } else { tracks(false) }
            HStack { Text("字号"); Slider(value:$player.tuning.scale,in:0.5...2,step:0.05) }
                .onChange(of:player.tuning.scale) { _,x in player.set("sub-scale",String(x)) }
            HStack { Text("位置"); Slider(value:$player.tuning.position,in:5...100,step:1) }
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
    var cloudList: some View {
        LazyVStack(alignment:.leading,spacing:8) {
            if !player.cloudStatus.isEmpty {
                Text(player.cloudStatus).font(.caption).foregroundStyle(Ink.secondary).lineLimit(2)
            }
            ForEach(player.cloudRows) { row in
                Button { player.selectSubtitle(row) } label: {
                    VStack(alignment:.leading,spacing:6) {
                        Text(row.title).lineLimit(2).multilineTextAlignment(.leading)
                        HStack(spacing:6) {
                            Tag(row.ext == "ass" ? "ASS 特效" : "SRT",Ink.cyan)
                            if row.is_bilingual { Tag("简英双语",Ink.gold) }
                            Text(row.provider).lineLimit(1).font(.caption2).foregroundStyle(Ink.secondary)
                            Spacer(minLength:0)
                            if player.downloading == row.id { ProgressView().controlSize(.small) }
                        }
                    }.padding(10).frame(maxWidth:.infinity,alignment:.leading).pane(14)
                }.disabled(player.downloading != nil || player.waiting)
            }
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
            }.scrollIndicators(.hidden)
        }
    }
    @ViewBuilder var audio: some View {
        tracks(true)
        Toggle(isOn:$player.tuning.night) {
            HStack {
                if player.tuning.night {
                    Image(systemName:"waveform").foregroundStyle(Ink.gold)
                        .symbolEffect(.variableColor.iterative,options:.repeating)
                }
                Text("深夜人声增强（DRC）")
            }
        }.onChange(of:player.tuning.night) { _,enabled in player.night(enabled) }
        Toggle("空间音频 · 系统多声道",isOn:$player.tuning.spatial)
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
        Toggle("超清锐化",isOn:$player.tuning.sharp)
            .onChange(of:player.tuning.sharp) { _,on in player.set("sharpen",on ? "0.7":"0") }
        Toggle("去色带修复",isOn:$player.tuning.deband)
            .onChange(of:player.tuning.deband) { _,on in player.set("deband",on ? "yes":"no") }
        Toggle("Anime4K 动漫超分",isOn:$player.tuning.anime)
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
                    ForEach(player.item.parts) { part in
                        Button {
                            close()
                            if part.id != player.item.id { player.store.playing = part }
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
            }.scrollIndicators(.hidden)
        }.padding(18).pane(28,heavy:true)
    }
}
