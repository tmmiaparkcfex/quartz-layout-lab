import SwiftUI
import MediaPlayer
import AVKit

enum Panel: String, CaseIterable {
    case comments = "弹幕", subtitles = "字幕", audio = "声场", video = "画质", episodes = "选集"
    @ViewBuilder var glyph: some View {
        switch self {
        case .comments: Text("弹").font(.system(size:19,weight:.bold))
        case .subtitles: Text("CC").font(.system(size:16,weight:.heavy,design:.rounded))
        case .audio: Image(systemName:"headphones")
        case .video: Image(systemName:"wand.and.stars")
        case .episodes: Image(systemName:"rectangle.stack.fill")
        }
    }
}
struct PlayerScreen: View {
    @StateObject private var player: Playback
    @State private var controls = true
    @State private var locked = false
    @State private var dash = false
    @State private var fan = false
    @State private var ripple: CGPoint?
    @State private var savedRate = 1.0
    @State private var token = UUID()
    @State private var panel: Panel?
    @State private var hideTask: Task<Void,Never>?
    @State private var hold = false
    @State private var extended = false
    @State private var column: Bool?
    @State private var initial = 0.0
    @State private var level = 0.0
    @State private var zoom: CGFloat = 1
    @State private var pinch: CGFloat = 1
    @State private var volume = MPVolumeView(frame:CGRect(x:0,y:0,width:110,height:30))
    @Environment(\.scenePhase) private var scene
    @State private var resume = false
    @State private var originalLight = UIScreen.main.brightness
    init(item: Selection,store: Cinema) {
        _player = StateObject(wrappedValue:Playback(item,store))
    }
    private var app: Cinema { player.store }
    private var f: Frame { player.frame }
    private var item: Selection { player.item }
    var body: some View {
        GeometryReader { geo in
            ZStack {
                Ink.black.ignoresSafeArea()
                picture.scaleEffect(zoom*pinch).ignoresSafeArea()
                if let native = player.native {
                    NativeSurface(source:native,fit:player.tuning.fit,ready:player.connectPiP).scaleEffect(zoom*pinch).ignoresSafeArea()
                }
                if player.tuning.ambilight {
                    Rectangle().stroke(player.light,lineWidth:20).blur(radius:22).opacity(0.74)
                        .ignoresSafeArea().allowsHitTesting(false)
                }
                if !player.live { DanmakuOverlayView(player:player).allowsHitTesting(false) }
                if let ripple {
                    Ripple(forward:ripple.x > geo.size.width/2).position(ripple).id(token).allowsHitTesting(false)
                }
                DeviceVolume(view:volume).frame(width:110,height:30).opacity(0.02).offset(x:-geo.size.width*2).allowsHitTesting(false)
                touchPlane(geo.size.width)
                if player.waiting && player.fault == nil { ProgressView().allowsHitTesting(false) }
                if controls && !locked && !hold {
                    VStack(spacing:0) {
                        top(geo.size).zIndex(dash ? 4:0)
                        Spacer()
                        bottom(geo.size.height).zIndex(2)
                    }.padding(.horizontal,20).padding(.vertical,8).transition(.opacity)
                }
                if !player.showLive && !locked && !dash && !fan && panel == nil && player.fault == nil {
                    Countdown(player:player).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.bottomTrailing)
                        .padding(.bottom,controls ? 112:18).padding(.trailing,20)
                }
                if hold {
                    HoldRate(speed:player.speed,expanded:extended).frame(maxHeight:.infinity,alignment:.top).padding(.top,12)
                        .transition(.scale(scale:0.6,anchor:.top).combined(with:.opacity))
                }
                if let column {
                    Energy(left:column,level:level).frame(maxWidth:.infinity,alignment:column ? .leading:.trailing)
                        .padding(.horizontal,32).allowsHitTesting(false)
                }
                if locked && controls {
                    Button { locked = false; reveal() } label: { Image(systemName:"lock.fill").iconButton(48) }
                        .frame(maxWidth:.infinity,alignment:.trailing).padding(20)
                }
                if let fault = player.fault {
                    VStack(spacing:12) {
                        Text(fault).font(Ink.card)
                        if player.share {
                            SecureField("提取码（仅本次使用）",text:$player.passcode).autocorrectionDisabled()
                                .textInputAutocapitalization(.never).padding(10).pane(12)
                        }
                        HStack {
                            Button("重试") { player.retry(player.line) }.padding(12).bubble()
                            Button("下一线路") { player.retry((player.line+1)%player.lineCount) }.padding(12).bubble().disabled(player.lineCount < 2)
                            Button("返回影片") { app.playing = nil }.padding(12).bubble()
                        }
                    }.padding(20).pane(24,heavy:true)
                }
            }.frame(width:geo.size.width,height:geo.size.height)
        }
        .keyboardHost()
        .persistentSystemOverlays(.hidden)
        .onAppear { reveal() }
        .onDisappear { hideTask?.cancel(); UIScreen.main.brightness = originalLight; player.stop() }
        .onChange(of:scene) { _, phase in
            guard player.native == nil else { return }
            if phase == .background { player.set("vid","no") }
            if phase == .active { player.set("vid","auto") }
        }
        .onChange(of:player.waiting) { _,waiting in if !waiting { reveal() } }
        .onChange(of:player.dragging) { _,_ in reveal() }
    }
    @ViewBuilder var picture: some View {
        #if DEBUG && targetEnvironment(simulator)
        if let source = player.simulatorPlayer { SampleSurface(source:source).onAppear { player.startSample() } }
        else { FilmSurface { player.start($0) } }
        #else
        FilmSurface { player.start($0) }
        #endif
    }
    private func top(_ size: CGSize) -> some View {
        HStack {
            Button { app.playing = nil } label: {
                HStack(spacing:7) {
                    Image(systemName:"chevron.left")
                    Text(item.movie.title).font(Ink.card).lineLimit(1).truncationMode(.tail)
                }.padding(.horizontal,14).frame(height:38).bubble()
            }.frame(maxWidth:max(80,(size.width-270)/2),alignment:.leading)
            Spacer()
            if player.canPiP {
                    Button { player.startPiP() } label: { Image(systemName:"pip.enter").iconButton() }
                }
                if player.canRoute { RoutePicker().frame(width:38,height:38).bubble().accessibilityLabel("AirPlay 音频输出") }
            Button { locked = true; dismiss() } label: { Image(systemName:"lock.open").iconButton() }
        }.frame(height:40)
            .overlay(alignment:.top) {
                Button { toggleDashboard() } label: {
                    VStack(spacing:0) {
                        HStack(spacing:8) {
                            Text(spec).foregroundStyle(Ink.gold).lineLimit(1).minimumScaleFactor(0.6)
                            Spacer()
                            Image(systemName:"waveform").symbolEffect(.variableColor.iterative,options:.repeating,isActive:!player.paused)
                            Text(f.rate.map { String(format:"%.1f Mbps",$0) } ?? "— Mbps").foregroundStyle(Ink.cyan)
                        }.font(Ink.mono).padding(.horizontal,14).frame(height:34)
                        if dash { Dashboard(player:player) }
                    }.frame(width:dash ? 352:214,height:dash ? 192:34,alignment:.top)
                        .pane(dash ? 28:17,heavy:true).iridescent(dash ? 28:17)
                        .clipped().contentShape(Rectangle())
                        // The HUD is a single button. Do not union the
                        // changing Chart marks into its touch/VoiceOver bounds.
                        .accessibilityElement(children:.ignore)
                        .accessibilityLabel(dashboardSummary)
                }
                // Commit both HUD dimensions in one layout pass. Interpolating
                // the hit region can leave VoiceOver / XCUITest with an intermediate
                // frame (e.g. 252.6 instead of 352) while chart samples update.
                .fixedSize()
                .transaction { $0.animation = nil }
                .animation(nil,value:dash)
                // 固定尺寸的透明命中层：动画只作用于可视卡片，不污染 VoiceOver/XCUITest 的 frame。
                .overlay(alignment:.top) {
                    Rectangle().fill(Color.clear)
                        .frame(width:dash ? 352:214,height:dash ? 192:34)
                        .contentShape(Rectangle())
                        .onTapGesture { toggleDashboard() }
                        .accessibilityElement(children:.ignore)
                        .accessibilityIdentifier("dashboard")
                        .accessibilityValue(dash ? "已展开":"已收起")
                }
            }
    }
    private func toggleDashboard() {
        Motion.liquidMorph.fire()
        withAnimation(Motion.liquid) { fan = false; panel = nil }
        dash.toggle()
        reveal()
    }
    private var dashboardSummary: String {
        let rate = f.rate.map { String(format:"%.1f Mbps",$0) } ?? "暂无码率"
        var values = ["播放仪表盘",spec,rate]
        if dash {
            values += ["缓冲 \(Int(f.cache)) 秒",f.codec,f.color,f.audio,f.hw,player.route]
            if let peak = player.rates.max() { values.append(String(format:"峰值 %.1f Mbps",peak)) }
        }
        return values.filter { !$0.isEmpty }.joined(separator:"，")
    }
    private var spec: String {
        let hdr = item.movie.best_spec?.hdr ?? ""
        let parts = [f.size.contains("3840") || f.size.contains("4096") ? "4K":f.size,
                     hdr.contains("Dolby") || hdr.contains("DV") ? "DV":"",
                     f.fps > 0 ? String(format:"%.0f fps",f.fps):""]
        return parts.filter { !$0.isEmpty }.joined(separator:" · ")
    }
    private func bottom(_ height: CGFloat) -> some View {
        HStack(spacing:12) {
            Button { player.pause(!player.paused); reveal() } label: {
                Image(systemName:player.paused ? "play.fill":"pause.fill").iconButton(42).iridescent()
            }
            if player.showLive {
                Label("LIVE",systemImage:"circle.fill").font(.caption.bold()).foregroundStyle(.red)
                if let bitrate = f.rate, bitrate.isFinite, bitrate > 0 {
                    Text(String(format:"%.1f Mbps",bitrate)).font(Ink.mono)
                }
                Menu("频道") {
                    ForEach(app.liveChannels) { channel in Button(channel.name) { app.playLive(channel) } }
                }
                Spacer()
            } else { Scrubber(player:player).shadow(radius:4) }
            if player.lineCount > 1 || player.live {
                Menu("线路 \(player.line+1)/\(player.lineCount)") {
                    ForEach(0..<player.lineCount,id:\.self) { i in Button("线路 \(i+1)") { player.retry(i) } }
                }
            }
            ZStack {
                ForEach(Array(Panel.allCases.enumerated()),id:\.offset) { i,p in
                    let pos = NavigationOrbit.petals[i]
                    if (!player.live || (p != .subtitles && p != .comments && p != .episodes)) && (player.native == nil || (p != .subtitles && p != .audio)) {
                    Button {
                        Motion.snappyPop.fire()
                        withAnimation(Motion.liquid) { panel = p; fan = false; dash = false }
                        reveal()
                    } label: { p.glyph.iconButton(44).contentShape(Circle()) }
                        .accessibilityLabel(p.rawValue).accessibilityIdentifier("petal\(i)")
                        .scaleEffect(fan ? 1:0.22).opacity(fan ? 1:0)
                        .offset(x:fan ? CGFloat(pos.0):0,y:fan ? CGFloat(pos.1):0)
                        .animation(Motion.pop.delay(fan ? 0.04*Double(i):0),value:fan)
                        .allowsHitTesting(fan).accessibilityHidden(!fan)
                    }
                }
                Button {
                    Motion.snappyPop.fire()
                    withAnimation(Motion.pop) { fan.toggle(); dash = false; panel = nil }
                    reveal()
                } label: {
                    Image(systemName:"sparkle").font(.title2).iconButton(52).iridescent()
                        .rotationEffect(.degrees(fan ? 45:0))
                }.accessibilityLabel("播控").accessibilityIdentifier("controlHub")
            }.frame(width:52,height:52)
        }.overlay(alignment:.bottomTrailing) {
            if let panel {
                let index = Panel.allCases.firstIndex(of:panel) ?? 0
                let pos = NavigationOrbit.petals[index]
                let cardHeight = min(CGFloat(ControlGeometry.height(Double(height))),max(1,height-124))
                let anchor = UnitPoint(x:1-CGFloat(abs(pos.0))/296,y:1-CGFloat(max(0,-pos.1-52))/cardHeight)
                ControlPanel(player:player,kind:panel,zoom:$zoom,close:dismiss)
                    .frame(width:296,height:cardHeight).pane(28,heavy:true).iridescent(28)
                    .transition(.scale(scale:0.12,anchor:anchor).combined(with:.opacity))
                    .padding(.bottom,54)
            }
        }
    }

    func touchPlane(_ width: CGFloat) -> some View {
        Color.clear.contentShape(Rectangle())
            .onTapGesture(count:2) { point in
                guard !locked, panel == nil else { return }
                player.seek(f.position+(point.x > width/2 ? 15:-15))
                Motion.magneticTick.fire()
                token = UUID()
                ripple = point
                let id = token
                Task { try? await Task.sleep(for:.milliseconds(720)); if token == id { ripple = nil } }
                reveal()
            }
            .onTapGesture {
                if panel != nil || dash || fan { dismiss() }
                else if controls { withAnimation(Motion.pop) { controls = false } }
                else { reveal() }
            }
            .simultaneousGesture(LongPressGesture(minimumDuration:0.3,maximumDistance:14)
                .sequenced(before:DragGesture(minimumDistance:0))
                .onChanged { state in
                    guard !locked, column == nil, panel == nil else { return }
                    if case .second(true,let v) = state {
                        if !hold {
                            savedRate = player.speed
                            Motion.snappyPop.fire()
                            withAnimation(Motion.pop) { hold = true; dash = false; player.rate(2,temporary:true) }
                        }
                        let dx = v?.translation.width ?? 0
                        if abs(dx)>6 && !extended { withAnimation(Motion.liquid) { extended = true } }
                        let value = min(3.0,max(1.5,2.0+Double((dx/32).rounded())*0.5))
                        if player.speed != value { Motion.magneticTick.fire(); withAnimation(Motion.tick) { player.rate(value,temporary:true) } }
                    }
                }.onEnded { _ in
                    if hold { withAnimation(Motion.pop) { player.rate(savedRate,temporary:true); hold = false; extended = false }; reveal() }
                })
            .simultaneousGesture(DragGesture(minimumDistance:14).onChanged { drag in
                guard !locked, panel == nil, !hold, abs(drag.translation.height) > abs(drag.translation.width) else { return }
                if column == nil {
                    column = drag.startLocation.x < width/2
                    initial = column == true ? Double(UIScreen.main.brightness):Double(AVAudioSession.sharedInstance().outputVolume)
                }
                level = min(max(0,initial-Double(drag.translation.height)/190),1)
                if column == true { UIScreen.main.brightness = CGFloat(level) }
                else if let s = volume.subviews.compactMap({$0 as? UISlider}).first {
                    s.value = Float(level); s.sendActions(for:.touchUpInside)
                }
            }.onEnded { _ in withAnimation(Motion.pop) { column = nil } })
            .simultaneousGesture(MagnifyGesture().onChanged { if !locked { pinch = $0.magnification } }.onEnded { _ in
                Motion.snappyPop.fire()
                withAnimation(Motion.pop) { zoom = max(1,min(3,zoom*pinch)); pinch = 1 }
            })
    }
    func reveal() {
        hideTask?.cancel()
        withAnimation(Motion.pop) { controls = true }
        hideTask = Task {
            #if DEBUG && targetEnvironment(simulator)
            if player.simulatorPlayer != nil { return }
            #endif
            try? await Task.sleep(for:.seconds(3))
            if !Task.isCancelled && !fan && panel == nil && !dash && !player.dragging && !player.waiting {
                withAnimation(Motion.pop) { controls = false }
            }
        }
    }
    func dismiss() { withAnimation(Motion.pop) { panel = nil; dash = false; fan = false }; reveal() }
}

private struct DeviceVolume: UIViewRepresentable {
    let view: MPVolumeView
    func makeUIView(context: Context) -> MPVolumeView { view }
    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}
private struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .white
        view.prioritizesVideoDevices = false
        return view
    }
    func updateUIView(_ uiView: AVRoutePickerView,context: Context) {}
}
private struct Energy: View {
    let left: Bool
    let level: Double
    @State private var stretch = false
    var body: some View {
        VStack {
            Color.clear.frame(width:22,height:136).bubble()
                .overlay(alignment:.bottom) { Capsule().fill(.white).frame(width:22,height:136*level).shimmer() }
                .scaleEffect(y:stretch ? 1.08:1)
            Image(systemName:left ? "sun.max.fill":"speaker.wave.2.fill").font(.caption)
        }.onChange(of:level == 0 || level == 1) { _,edge in
            if edge {
                withAnimation(Motion.pop) { stretch = true }
                Task { try? await Task.sleep(for:.milliseconds(100)); withAnimation(Motion.pop) { stretch = false } }
            }
        }
    }
}
private struct HoldRate: View {
    let speed: Double
    let expanded: Bool
    var body: some View {
        HStack(spacing:16) {
            Image(systemName:"forward.fill")
            if expanded {
                ForEach([1.5,2,2.5,3],id:\.self) { n in
                    Text(String(format:"%.1fx",n)).foregroundStyle(n == speed ? Ink.cyan:Ink.secondary)
                }
            } else { Text("2.0x  左右微滑变速") }
        }.font(Ink.mono).padding(.horizontal,20).frame(height:40).bubble()
    }
}

private struct Ripple: View {
    var forward: Bool
    @State private var expand = false
    var body: some View {
        ZStack {
            Circle().stroke(Ink.cyan,lineWidth:1).frame(width:32,height:32).scaleEffect(expand ? 5:0.4)
            Text(forward ? "+15s":"−15s").font(Ink.mono.bold()).offset(y:expand ? -32:0)
        }.shadow(color:Ink.cyan,radius:8).opacity(expand ? 0:1)
            .onAppear { withAnimation(.easeOut(duration:0.68)) { expand = true } }
    }
}

private struct NativeSurface: UIViewRepresentable {
    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
    }
    let source: AVPlayer
    let fit: Int
    let ready: (AVPlayerLayer) -> Void
    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        if let layer = view.layer as? AVPlayerLayer {
            layer.player = source
            layer.videoGravity = .resizeAspect
            DispatchQueue.main.async { ready(layer) }
        }
        return view
    }
    func updateUIView(_ view: Surface, context: Context) {
        guard let layer = view.layer as? AVPlayerLayer else { return }
        layer.videoGravity = fit == 2 ? .resizeAspectFill : .resizeAspect
        if layer.player !== source {
            layer.player = source
            DispatchQueue.main.async { ready(layer) }
        }
    }
}
