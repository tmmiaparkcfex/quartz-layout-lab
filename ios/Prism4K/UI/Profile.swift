import SwiftUI

struct Profile: View {
    @EnvironmentObject var app: Cinema
    let portal: Namespace.ID
    @AppStorage("cleanup") private var cleanup = true
    @AppStorage("ambilight") private var ambilight = true
    @AppStorage("night") private var night = false
    @AppStorage("comments.enabled") private var enabled = true
    private let providers: [Drive] = [.pan115,.quark,.mobile_cloud,.tianyi_cloud]
    private let colors = [Color(rgb:0x487BFF),Color(rgb:0x966BFA),Color(rgb:0x17BB9D),Color(rgb:0xFE784F)]
    private let icons = ["square.stack.3d.up.fill","circle.hexagongrid.fill","cloud.fill","cloud.sun.fill"]

    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:12) {
                archive
                collection
                HStack {
                    Text("个人网盘通行证").font(Ink.section)
                    Spacer()
                    Button("绑定网盘") { open(nil) }.font(.caption.bold()).foregroundStyle(Ink.cyan).padding(8)
                }
                passes
                HStack {
                    Text("播放偏好").font(Ink.section)
                    Spacer()
                    Button { withAnimation(Motion.stage) { app.showService = true } } label: {
                        HStack(spacing:6) {
                            Image(systemName:"slider.horizontal.3").foregroundStyle(Ink.cyan)
                            Text("高级与网络服务")
                            Image(systemName:"chevron.right").font(.caption2)
                        }.font(.caption.bold()).padding(.horizontal,12).frame(height:32)
                            .aurora(Ink.cyan.opacity(0.68),16).frame(minHeight:44).contentShape(Rectangle())
                    }.accessibilityIdentifier("advanced")
                }
                VStack(spacing:1) {
                    preference("在线彩色弹幕","text.bubble.fill",Ink.cyan,$enabled)
                    preference("屏幕溢光","light.max",Ink.violet,$ambilight)
                    preference("退播清理缓存","sparkles",Ink.green,$cleanup)
                        .accessibilityHint("只清理本应用创建并核验归属的临时文件")
                    preference("深夜人声增强","moon.stars.fill",Ink.gold,$night)
                }.padding(.horizontal,12).padding(.vertical,5).aurora(Color(rgb:0x455986).opacity(0.55),23)
            }.padding(.horizontal,18).padding(.top,14).padding(.bottom,140)
        }.scrollDismissesKeyboard(.interactively)
    }
    private var archive: some View {
        VStack(spacing:16) {
            HStack(spacing:10) {
                Image(systemName:"play.square.stack.fill").font(.title3).iconButton(38)
                Text("私人影院档案").font(Ink.section)
                Spacer()
                Text("PRISM").font(.caption2.bold()).tracking(2.5).foregroundStyle(.white.opacity(0.7))
            }
            HStack(spacing:4) {
                number("\(app.watched.count)","已观看")
                Divider().frame(height:30)
                number("\(app.favorites.count)","我的收藏")
                Divider().frame(height:30)
                number(app.reclaimed == 0 ? "0 B":ByteCountFormatter.string(fromByteCount:app.reclaimed,countStyle:.file),"已释放缓存")
            }
        }.padding(16).background {
            ZStack {
                LinearGradient(colors:[Color(rgb:0x305A91),Color(rgb:0x242459),Color(rgb:0x5D327E)],startPoint:.topLeading,endPoint:.bottomTrailing)
                RadialGradient(colors:[Ink.cyan.opacity(0.6),.clear],center:.bottomLeading,startRadius:4,endRadius:175)
                RadialGradient(colors:[Ink.violet.opacity(0.7),.clear],center:.topTrailing,startRadius:0,endRadius:150)
                Image(systemName:"triangle").font(.system(size:158,weight:.ultraLight)).foregroundStyle(.white.opacity(0.13))
                    .rotationEffect(.degrees(24)).offset(x:93,y:-15)
            }
        }.continuous(27).iridescent(27).shadow(color:Ink.violet.opacity(0.24),radius:15)
    }
    private func number(_ value: String,_ title: String) -> some View {
        VStack(spacing:5) {
            Text(value).font(.system(size:23,weight:.bold,design:.rounded)).lineLimit(1).minimumScaleFactor(0.52)
            Text(title).font(.caption.weight(.medium)).foregroundStyle(.white.opacity(0.8))
        }.frame(maxWidth:.infinity)
    }
    private var collection: some View {
        let saved = app.savedMovies
        return VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("我的收藏").font(Ink.section)
                Spacer()
                if !saved.isEmpty {
                    Button("全部  ›") { app.expanded = Shelf(id:"watch",title:"我的收藏",items:saved) }.font(.caption.bold()).foregroundStyle(Ink.secondary)
                }
            }
            if saved.isEmpty {
                Button { app.tab = 2 } label: {
                    Label(app.favorites.isEmpty ? "去发现喜欢的影片":"暂无可用封面 · 去发现",systemImage:"star").padding(14).aurora(Ink.gold.opacity(0.48))
                }.font(Ink.card)
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(spacing:9) {
                        ForEach(saved) { m in
                            Button { app.show(m,"saved"+m.id) } label: {
                                Artwork(movie:m).frame(width:68,height:102).continuous(12)
                            }.accessibilityLabel(m.title).accessibilityIdentifier("saved"+m.id)
                        }
                    }
                }.scrollIndicators(.hidden).scrollDismissesKeyboard(.interactively)
            }
        }
    }
    private func open(_ drive: Drive?) {
        app.initialDrive = drive
        withAnimation(Motion.stage) { app.binding = true }
    }
    private var passes: some View {
        ScrollView(.horizontal) {
            HStack(spacing:10) {
                ForEach(providers.indices,id:\.self) { i in
                    let drive = providers[i]
                    let active = app.drives.contains(drive)
                    Button { open(drive) } label: {
                        VStack(alignment:.leading,spacing:10) {
                            HStack {
                                Image(systemName:icons[i]).font(.title3)
                                Spacer()
                                Image(systemName:"arrow.up.right").font(.caption2)
                            }
                            Text(drive.name).font(Ink.card)
                            HStack(spacing:6) {
                                if active { Pulse() } else { Circle().fill(.white.opacity(0.6)).frame(width:6,height:6) }
                                Text(active ? "已授权":(drive == .pan115 ? "未绑定":"待合作授权")).font(.caption2.weight(.medium))
                            }
                        }.padding(12).frame(width:114,height:102,alignment:.leading).aurora(colors[i],18)
                    }.accessibilityIdentifier("pass\(i)")
                }
            }
        }.scrollIndicators(.hidden).scrollDismissesKeyboard(.interactively)
    }
    private func preference(_ title: String,_ icon: String,_ tint: Color,_ value: Binding<Bool>) -> some View {
        HStack(spacing:0) {
            Image(systemName:icon).font(.callout.weight(.semibold)).foregroundStyle(.white)
                .frame(width:30,height:30).background(tint.gradient,in:RoundedRectangle(cornerRadius:10))
            CrystalToggle(title,isOn:value,compact:true).accessibilityIdentifier("preference-"+title)
        }
    }
}
