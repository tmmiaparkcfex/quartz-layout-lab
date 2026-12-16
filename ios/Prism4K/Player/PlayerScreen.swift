import SwiftUI
import MediaPlayer
import AVKit

enum Panel: String, CaseIterable {
    case subtitles = "字幕", audio = "声场", video = "画质", speed = "倍速", episodes = "选集"
}
struct PlayerScreen: View {
    @StateObject private var player: Playback
    @State private var controls = true
    @State private var locked = false
    @State private var dash = false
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
                FilmSurface { player.start($0) }.scaleEffect(zoom*pinch).ignoresSafeArea()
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
                if !locked && !dash && panel == nil && player.fault == nil {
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
                if panel == .episodes {
                    EpisodeDrawer(player:player) { dismiss() }.frame(width:320).padding(14)
                        .frame(maxWidth:.infinity,alignment:.trailing).transition(.move(edge:.trailing))
                }
                if locked && controls {
                    Button { locked = false; reveal() } label: { Image(systemName:"lock.fill").iconButton(48) }
                        .frame(maxWidth:.infinity,alignment:.trailing).padding(20)
                }
                if let fault = player.fault {
                    VStack(spacing:12) {
                        Text(fault).font(Ink.card)
                        Button("返回影片") { app.playing = nil }.padding(12).bubble()
                    }.padding(20).pane(24,heavy:true)
                }
            }.frame(width:geo.size.width,height:geo.size.height)
        }
        .persistentSystemOverlays(.hidden)
        .onAppear { reveal() }
        .onDisappear { hideTask?.cancel(); UIScreen.main.brightness = originalLight; player.stop() }
        .onChange(of:scene) { _, phase in
            if phase == .background { resume = !player.paused; player.pause(true); player.set("vid","no") }
            if phase == .active && resume { player.set("vid","auto"); player.pause(false); resume = false }
            else if phase == .active { player.set("vid","auto") }
        }
        .onChange(of:player.dragging) { _,_ in reveal() }
    }
    private func top(_ size: CGSize) -> some View {
        let available = max(0,size.width-64)
        let center = min(220,available*0.39)
        let side = max(0,(available-center-16)/2)
        let popupHeight = max(0,size.height-8-50-10-8)
        return HStack(spacing:8) {
            HStack(spacing:6) {
                Button { app.playing = nil } label: { Image(systemName:"chevron.left").frame(width:32,height:38) }
                Text(item.movie.title).font(Ink.card).lineLimit(1).truncationMode(.tail)
            }.frame(width:side,alignment:.leading)
            Button {
                Motion.liquidMorph.fire()
                withAnimation(Motion.liquid) { panel = nil; dash.toggle() }
                reveal()
            } label: {
                HStack(spacing:6) {
                    Text(spec).lineLimit(1).minimumScaleFactor(0.65)
                    Image(systemName:dash ? "chevron.up" : "chevron.down").font(.caption2)
                }.font(Ink.mono).padding(.horizontal,10).frame(height:32).bubble()
            }.frame(width:center)
            HStack(spacing:14) {
                RoutePicker().frame(width:32,height:32)
                Button { locked = true; dismiss() } label: { Image(systemName:"lock.open").frame(width:32,height:38) }
            }.frame(width:side,alignment:.trailing)
        }.padding(.horizontal,12).frame(height:50).bubble()
            .overlay(alignment:.top) {
                if dash {
                    ScrollView {
                        Dashboard(player:player)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(width:min(380,max(0,size.width-40)),height:min(184,popupHeight))
                    .pane(24,heavy:true)
                    .padding(.top,60)
                    .transition(.scale(scale:0.55,anchor:.top).combined(with:.opacity))
                }
            }
    }
    private var spec: String {
        let hdr = item.movie.best_spec?.hdr ?? ""
        let parts = [f.size.contains("3840") || f.size.contains("4096") ? "4K":f.size,
                     hdr.contains("Dolby") || hdr.contains("DV") ? "DV":"",
                     f.fps > 0 ? String(format:"%.0f fps",f.fps):""]
        return parts.filter { !$0.isEmpty }.joined(separator:" · ")
    }
    private func bottom(_ height: CGFloat) -> some View {
        VStack(spacing:0) {
            Scrubber(player:player)
            HStack(spacing:12) {
                Button { player.seek(f.position-15); reveal() } label: { Image(systemName:"gobackward.15").iconButton(36) }
                Button { player.pause(!player.paused); reveal() } label: {
                    Image(systemName:player.paused ? "play.fill":"pause.fill").iconButton(40)
                }
                Button { player.seek(f.position+15); reveal() } label: { Image(systemName:"goforward.15").iconButton(36) }
                Spacer(minLength:0)
                ForEach(Panel.allCases,id:\.self) { p in
                    if p != .episodes || item.episode != nil {
                        Button {
                            Motion.snappyPop.fire()
                            withAnimation(Motion.pop) { dash = false; panel = panel == p ? nil:p }
                            reveal()
                        } label: {
                            Text(p.rawValue).font(Ink.card).foregroundStyle(panel == p ? Ink.cyan:Ink.primary)
                                .frame(minWidth:36,minHeight:40)
                        }.overlay(alignment:.topTrailing) {
                            if panel == p && p != .episodes {
                                let lift = min(280,max(140,height-100))
                                ControlPanel(player:player,kind:p,zoom:$zoom)
                                    .frame(width:312,height:lift).pane(24,heavy:true)
                                    .offset(x:cardShift(p),y:-lift-12)
                                    .transition(.scale(scale:0.86,anchor:UnitPoint(x:1-cardShift(p)/312,y:1))
                                        .combined(with:.offset(y:16)).combined(with:.opacity))
                            }
                        }
                    }
                }
            }
        }.padding(.horizontal,16).padding(.vertical,6)
            .background { Color.clear.pane(24) }
    }
    func cardShift(_ p: Panel) -> CGFloat {
        let n = Panel.allCases.firstIndex(of:p) ?? 0
        return CGFloat(max(0,(item.episode == nil ? 3:4)-n))*48
    }

    func touchPlane(_ width: CGFloat) -> some View {
        Color.clear.contentShape(Rectangle())
            .onTapGesture {
                if panel != nil || dash { dismiss() }
                else if controls { withAnimation(Motion.pop) { controls = false } }
                else { reveal() }
            }
            .simultaneousGesture(LongPressGesture(minimumDuration:0.3,maximumDistance:14)
                .sequenced(before:DragGesture(minimumDistance:0))
                .onChanged { state in
                    guard !locked, column == nil, panel == nil else { return }
                    if case .second(true,let v) = state {
                        if !hold {
                            Motion.snappyPop.fire()
                            withAnimation(Motion.pop) { hold = true; dash = false; player.rate(2) }
                        }
                        let dx = v?.translation.width ?? 0
                        if abs(dx)>6 && !extended { withAnimation(Motion.liquid) { extended = true } }
                        let value = min(3.0,max(1.5,2.0+Double((dx/32).rounded())*0.5))
                        if player.speed != value { Motion.magneticTick.fire(); withAnimation(Motion.tick) { player.rate(value) } }
                    }
                }.onEnded { _ in
                    if hold { withAnimation(Motion.pop) { player.rate(1); hold = false; extended = false }; reveal() }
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
            try? await Task.sleep(for:.seconds(3))
            if !Task.isCancelled && panel == nil && !dash && !player.dragging {
                withAnimation(Motion.pop) { controls = false }
            }
        }
    }
    func dismiss() { withAnimation(Motion.pop) { panel = nil; dash = false }; reveal() }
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
        view.prioritizesVideoDevices = true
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
            Color.clear.frame(width:8,height:136).bubble()
                .overlay(alignment:.bottom) { Capsule().fill(.white).frame(width:8,height:136*level).shimmer() }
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
