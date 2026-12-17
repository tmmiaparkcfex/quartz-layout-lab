import SwiftUI
import UniformTypeIdentifiers
import CoreImage.CIFilterBuiltins

struct AddSource: View {
    @EnvironmentObject var app: Cinema
    @State private var kind: Connection.Kind?
    @State private var entry = Connection(kind:.local)
    @State private var picking = false
    @State private var status = ""
    @State private var task: Task<Void,Never>?
    @State private var folder = false
    @State private var require4K = false
    @State private var enrich = true
    @State private var sync = false
    var body: some View {
        ZStack(alignment:.bottom) {
            Color(rgb:0x040508).opacity(0.30).ignoresSafeArea().onTapGesture { close() }
            ScrollView {
            VStack(spacing:18) {
                HStack {
                    Text(kind?.rawValue ?? "添加来源").font(Ink.section)
                    Spacer()
                    Button { close() } label: { Image(systemName:"xmark").iconButton() }.accessibilityIdentifier("sourceClose")
                }
                if let kind {
                    if kind == .tvbox { tvFields }
                    else if kind == .local {
                        Button { folder = false; picking = true } label: { Label("从「文件」选片",systemImage:"film").cta() }
                        Button { folder = true; picking = true } label: { Label("打开目录",systemImage:"folder").padding().bubble() }
                        if app.drives.contains(.pan115) {
                            TextField("115 目录 ID · 留空为根目录",text:$entry.address).keyboardType(.numberPad).padding().pane(16)
                            Button("直连 115 原目录") { entry.pan = true; connect(entry) }.padding().bubble()
                        }
                        Button("绑定个人网盘") { close(); app.binding = true }.font(Ink.card)
                    } else { fields(kind) }
                } else {
                    LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:8),count:3),spacing:10) {
                        ForEach(app.addingChoices ?? Connection.Kind.allCases,id:\.self) { value in
                            Button {
                                withAnimation(Motion.pop) { kind = value; entry = Connection(kind:value) }
                            } label: {
                                VStack(spacing:12) {
                                    Image(systemName:value.icon).font(.title2).foregroundStyle(Ink.cyan)
                                    Text(value.rawValue).font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.65)
                                }.frame(maxWidth:.infinity).frame(height:104).pane(18)
                            }
                        }
                    }
                }
                if !status.isEmpty { Text(status).font(Ink.card).foregroundStyle(Ink.secondary) }
            }.padding(20)
            }.scrollDismissesKeyboard(.interactively).frame(maxHeight:560)
                .background(Ink.black.opacity(0.72)).pane(30,heavy:true).iridescent(30).padding(12).transition(.move(edge:.bottom))
        }.keyboardHost().onDisappear { app.addingChoices = nil }.onAppear {
            if let initial = app.addingKind { kind = initial; entry = Connection(kind:initial); app.addingKind = nil }
        }.fileImporter(isPresented:$picking,allowedContentTypes:folder ? [.folder]:[.data]) { result in
            do {
                let url = try result.get()
                guard url.startAccessingSecurityScopedResource() else { throw PrismError.denied }
                defer { url.stopAccessingSecurityScopedResource() }
                var local = Connection(kind:.local)
                local.bookmark = try url.bookmarkData(options:.minimalBookmark,includingResourceValuesForKeys:nil,relativeTo:nil)
                connect(local)
            } catch { status = "无法读取所选文件" }
        }
    }
    var tvFields: some View {
        VStack(spacing:10) {
            TextField("订阅地址、JSON 或 M3U",text:$entry.address,axis:.vertical)
                .accessibilityIdentifier("subscriptionInput")
                .lineLimit(2...4).padding(12).pane(16).textInputAutocapitalization(.never).autocorrectionDisabled()
            Text("苹果 CMS · T4 HTTP · M3U · JSON。不执行安卓 JAR。仅添加信任的订阅，HTTP 明文可能被篡改。").font(.caption).foregroundStyle(Ink.secondary)
            CrystalToggle("仅保留 4K 片源",isOn:$require4K).accessibilityIdentifier("filter4K")
            CrystalToggle("使用 TMDB 海报与双语字幕",isOn:$enrich)
            CrystalToggle("同步到影片服务",isOn:$sync)
            Text(sync ? "仅同步不含查询参数的外部链接和片名。" : "按来源标注筛选；实际规格以播放时为准。")
                .font(.caption).foregroundStyle(Ink.secondary)
            Button {
                entry.require4K = require4K; entry.enrich = enrich; entry.sync = sync
                connect(entry)
            } label: { Text("导入订阅源").cta() }.disabled(entry.address.isEmpty)
        }
    }
    func fields(_ type: Connection.Kind) -> some View {
        let user = type == .smb || type == .dav
        return VStack(spacing:12) {
            TextField(type == .smb ? "smb://主机/共享名/目录" : "https://服务器/服务根路径",text:$entry.address).padding().pane(16)
            if user { TextField("用户名",text:$entry.username).padding().pane(16) }
            SecureField(user ? "密码" : "专用 API Token",text:$entry.secret).padding().pane(16)
            Text("仅保存在此设备的钥匙串中").font(.caption).foregroundStyle(Ink.secondary)
            Button { connect(entry) } label: { Text("连接媒体库").cta() }
        }.autocorrectionDisabled().textInputAutocapitalization(.never)
    }
    func connect(_ value: Connection) {
        task?.cancel()
        status = "正在连接…"
        task = Task {
            do { try await app.add(value) }
            catch let failure as ImportFailure { status = failure.detail }
            catch PrismError.malformed where value.kind == .tvbox { status = "无法解析订阅，请核对 CMS、T4、M3U 或 JSON 格式与大小" }
            catch PrismError.denied where value.kind == .tvbox { status = "订阅不可访问或地址受限，请检查公开 HTTP / HTTPS 地址及重定向" }
            catch PrismError.empty { status = "没有可导入的视频或分享链接，请检查筛选条件" }
            catch PrismError.reauthorize { app.drives = Drives.bound; status = "授权已失效，请重新扫码" }
            catch { if !Task.isCancelled { status = "连接未完成，请核对地址、权限和凭据" } }
        }
    }
    func close() { task?.cancel(); withAnimation(Motion.stage) { app.adding = false } }
}

struct AdvancedServices: View {
    @EnvironmentObject var app: Cinema
    @AppStorage("intro") private var intro = false
    @AppStorage("subtitle") private var language = "zh,chi,zho"
    @AppStorage("magnet") private var magnet = true
    @State private var endpoint = ""
    @State private var server = ""
    @State private var magnetStatus = ""
    @State private var check = UUID()
    @State private var custom = ""
    var body: some View {
        ZStack(alignment:.bottom) {
            Color.black.opacity(0.52).ignoresSafeArea().onTapGesture { close() }
            VStack(spacing:12) {
                VStack(spacing:10) {
                    Capsule().fill(Ink.secondary).frame(width:44,height:4)
                    HStack {
                        Text("高级与网络服务").font(Ink.section)
                        Spacer()
                        Button(action:close) { Image(systemName:"xmark").iconButton(38) }
                            .accessibilityIdentifier("advancedClose")
                    }
                }.contentShape(Rectangle()).gesture(DragGesture().onEnded { v in
                    if v.translation.height > 55 { close() }
                })
                ScrollView {
                    VStack(alignment:.leading,spacing:16) {
                        service
                        VStack(alignment:.leading,spacing:12) {
                            Text("弹幕与字幕").font(Ink.section)
                            TextField("danmu_api / 弹弹play v2 根地址",text:$custom).keyboardType(.URL).padding(12).aurora(Ink.cyan.opacity(0.4),14)
                            Text("优先使用本机缓存。自定义服务会收到片名和集数，地址仅存本机钥匙串。优酷、芒果需聚合源提供。")
                                .font(.caption).foregroundStyle(Ink.secondary)
                            Button("保存弹幕服务") { save() }.padding(10).bubble()
                        }.padding(16).aurora(Ink.violet.opacity(0.52))
                        playback
                        credits
                    }.padding(.bottom,24).font(Ink.card)
                }.scrollDismissesKeyboard(.interactively)
            }.padding(16).frame(maxHeight:680).background(Ink.black.opacity(0.75))
                .pane(30,heavy:true).iridescent(30).padding(12)
        }.keyboardHost().accessibilityAddTraits(.isModal)
            .autocorrectionDisabled().textInputAutocapitalization(.never).tint(Ink.cyan)
            .onAppear {
                custom = Vault.read(String.self,"danmu") ?? ""
                endpoint = app.api.base
                server = UserDefaults.standard.string(forKey:"torrServer") ?? ""
            }
    }
    private func close() { CinemaKeyboard.dismiss(); withAnimation(Motion.stage) { app.showService = false } }
    private func save() {
        guard custom.isEmpty || (try? PrismAPI(base:custom).request("api/v2")) != nil else {
            app.notice("请填写 HTTPS 或局域网根地址"); return
        }
        do {
            try Vault.store(custom,"danmu")
            app.notice("服务设置已保存")
            Task { await app.refresh(); await app.refreshLibraries() }
        } catch { app.notice("钥匙串写入失败") }
    }
    private var credits: some View {
        VStack(alignment:.leading,spacing:10) {
            Text("关于 Prism · 3.3").font(Ink.section)
            // Original, unaltered blue_short from https://www.themoviedb.org/about/logos-attribution
            Image("TMDBMark").renderingMode(.original).resizable().scaledToFit().frame(width:108)
                .accessibilityLabel("TMDB")
            Text("离线精选使用 AI 创作的插画，非官方海报。评分为 TMDB 快照，片单不代表已取得播放来源。")
            Text("This product uses the TMDB API but is not endorsed or certified by TMDB.")
        }.font(.caption).foregroundStyle(Ink.secondary).padding(16).aurora(Ink.cyan.opacity(0.35))
    }
    private var playback: some View {
        VStack(spacing:16) {
            CrystalToggle("默认跳过片头",isOn:$intro)
            HStack {
                Text("字幕偏好")
                Spacer()
                TextField("语言代码",text:$language).multilineTextAlignment(.trailing).frame(width:140)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            CrystalToggle("磁力流式兜底",isOn:$magnet)
            if magnet {
                TextField("TorrServer · 留空使用影片中控",text:$server)
                    .keyboardType(.URL).autocorrectionDisabled().textInputAutocapitalization(.never)
                    .padding(12).pane(14)
                Text("仅用于获授权内容。仅填可信局域网根地址，例如 http://192.168.1.5:8090，不含账号或密码。")
                    .font(.caption).foregroundStyle(Ink.secondary)
                HStack {
                    Text(magnetStatus).font(.caption).foregroundStyle(Ink.secondary)
                    Spacer()
                    Button("保存并检测") {
                        let value = server.trimmingCharacters(in:.whitespacesAndNewlines)
                        guard value.isEmpty || (try? MagnetBridge.localRoot(value)) != nil else {
                            app.notice("请输入受信任的本机或局域网根地址"); return
                        }
                        UserDefaults.standard.set(value,forKey:"torrServer")
                        check = UUID()
                    }.padding(10).bubble()
                }.task(id:check) {
                    magnetStatus = "检测中…"
                    let bridge = MagnetBridge(api:app.api,torrServer:UserDefaults.standard.string(forKey:"torrServer") ?? "")
                    do {
                        let status = try await bridge.health()
                        if !Task.isCancelled { magnetStatus = status }
                    } catch {
                        if !Task.isCancelled { magnetStatus = "引擎未配置或不可达" }
                    }
                }
            }
        }.padding(16).aurora(Ink.cyan.opacity(0.5))
    }
    private var service: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("影片服务").font(Ink.section)
            Text("例如 http://192.168.x.x:8000/api/v1").font(.caption).foregroundStyle(Ink.secondary)
            TextField("HTTPS 或局域网 HTTP · 含 /api/v1",text:$endpoint).padding(12).pane(16)
                .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
            Button("保存并刷新") {
                guard (try? PrismAPI(base:endpoint).request("home")) != nil else { app.notice("请输入 HTTPS 服务或可信本机/局域网地址"); return }
                UserDefaults.standard.set(endpoint,forKey:"service")
                check = UUID()
                Task { await app.refresh(); app.notice(app.offline ? "暂未连接影片服务":"片库已同步") }
            }.padding(12).bubble()
        }.padding(16).aurora(Ink.cyan.opacity(0.5)).id("service")
    }
}

private struct CardTurn: ViewModifier {
    var angle: Double
    func body(content: Content) -> some View {
        content.rotation3DEffect(.degrees(angle),axis:(x:0,y:1,z:0),perspective:0.65)
    }
    static func from(_ angle: Double) -> AnyTransition {
        .modifier(active:CardTurn(angle:angle),identity:CardTurn(angle:0)).combined(with:.opacity)
    }
}

struct BindCard: View {
    @EnvironmentObject var app: Cinema
    @State private var drive: Drive?
    @State private var clientID = Pan115Provider.appID
    @State private var attempt = UUID()
    @State private var saving = false
    @FocusState private var editingID: Bool
    @State private var qr: UIImage?
    @State private var appLink: URL?
    @StateObject private var authorization = OfficialAuthorization()
    @State private var success = false
    @State private var error: String?
    private let drives: [Drive] = [.mobile_cloud,.tianyi_cloud,.quark,.pan115]
    var body: some View {
        ZStack(alignment:.bottom) {
            Color(rgb:0x040508).opacity(0.30).ignoresSafeArea().onTapGesture { close() }
            ZStack {
                // Keep only the visible face in the hierarchy. Leaving a mirrored
                // ScrollView over the front can capture taps after a reverse turn.
                if let drive {
                    ScrollView {
                        back.padding(.vertical,4).frame(maxWidth:.infinity)
                    }.scrollIndicators(.visible).scrollDismissesKeyboard(.interactively)
                        .padding(20).frame(maxWidth:.infinity,maxHeight:520)
                        .pane(32,heavy:true).iridescent(32).id(drive)
                        .transition(CardTurn.from(-90))
                } else {
                    front.padding(20).frame(maxWidth:.infinity,maxHeight:520)
                        .pane(32,heavy:true).iridescent(32)
                        .transition(CardTurn.from(90))
                }
            }.padding(12).transition(.move(edge:.bottom)).accessibilityAddTraits(.isModal)
        }.keyboardHost().onAppear {
            if let initial = app.initialDrive {
                app.initialDrive = nil
                withAnimation(Motion.liquid) { drive = initial; attempt = UUID() }
            }
        }.task(id:attempt) { await login() }
            .onDisappear { authorization.close() }
    }
    var front: some View {
        VStack(alignment:.leading,spacing:20) {
            Text("绑定个人网盘").font(.system(size:25,weight:.bold))
            Text("凭证仅存本机钥匙串。分享接收需另获官方权限。").font(Ink.card).foregroundStyle(Ink.secondary)
            LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:12) {
                ForEach(drives.indices,id:\.self) { i in
                    Button {
                        Motion.liquidMorph.fire()
                        withAnimation(Motion.liquid) { drive = drives[i]; attempt = UUID() }
                    } label: {
                        VStack(spacing:12) {
                            Image(systemName:["cloud.fill","cloud.sun.fill","circle.hexagongrid.fill","square.stack.3d.up.fill"][i]).font(.largeTitle)
                            Text(drives[i].name).font(Ink.card)
                            Tag(["待合作授权","待合作授权","待合作授权","个人文件"][i],[Ink.green,Ink.cyan,Ink.gold,Color(rgb:0xBF5AF2)][i])
                        }.frame(maxWidth:.infinity).frame(height:136).pane(18)
                    }.accessibilityIdentifier("drive"+String(i))
                }
            }
            Button(action:close) {
                Text("暂不绑定").frame(maxWidth:.infinity,minHeight:44).contentShape(Rectangle())
            }.accessibilityIdentifier("bindClose")
        }
    }
    var back: some View {
        VStack(spacing:12) {
            HStack {
                Text(drive?.name ?? "").font(Ink.section)
                Spacer()
                if !success {
                    Button("返回") {
                        editingID = false
                        Motion.liquidMorph.fire()
                        authorization.close()
                        withAnimation(Motion.liquid) {
                            drive = nil; qr = nil; appLink = nil; error = nil; attempt = UUID()
                        }
                    }.padding(10).bubble().disabled(saving).accessibilityIdentifier("bindBack")
                }
            }
            if drive == .pan115 && !success {
                credentials
                if app.drives.contains(.pan115) {
                    Button("解绑 115") {
                        Task {
                            await Pan115Provider.logout()
                            for c in app.connections where c.pan { app.remove(c.id) }
                            app.drives = Drives.bound
                            close()
                        }
                    }.padding(12).bubble()
                }
            }
            if success {
                Image(systemName:"checkmark.circle.fill").font(.system(size:88)).foregroundStyle(Ink.green)
                    .padding().shimmer().transition(.scale.combined(with:.opacity))
            } else if let error {
                Image(systemName:"lock.shield").font(.largeTitle).foregroundStyle(Ink.cyan)
                Text(error).font(Ink.card)
            } else if let qr {
                Image(uiImage:qr).interpolation(.none).resizable().frame(width:216,height:216).padding().background(.white).continuous(16)
                Text("请用官方 App 扫码并确认").font(Ink.card)
                if let appLink {
                    Button {
                        if !authorization.show(appLink) { app.notice("请使用官方 App 扫码") }
                    } label: { Text("打开官方网页快捷授权").cta() }
                } else {
                    Text("官方未提供快捷链接，请扫码。").font(.caption).foregroundStyle(Ink.secondary)
                }
            } else if let drive, app.drives.contains(drive) { Text("已授权 · 仅限个人文件") }
            else { ProgressView() }
        }
    }
    private var credentials: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                TextField("115 AppID · 需官方获批",text:$clientID).keyboardType(.numberPad)
                    .focused($editingID).padding(12).pane(14).accessibilityIdentifier("client115")
                Button("保存") {
                    editingID = false
                    let id = clientID.trimmingCharacters(in:.whitespacesAndNewlines)
                    guard id.isEmpty || Pan115Wire.validApp(id) else {
                        app.notice("请核对数字 AppID"); return
                    }
                    saving = true
                    authorization.close()
                    qr = nil; error = nil; appLink = nil; attempt = UUID()
                    Task {
                        defer { saving = false; attempt = UUID() }
                        do {
                            let changed = id != Pan115Provider.appID
                            try await Pan115Provider.configure(id)
                            if changed {
                                for c in app.connections where c.pan { app.remove(c.id) }
                                app.drives = Drives.bound
                            }
                            app.notice(id.isEmpty ? "已移除 115 AppID":"AppID 已存入本机钥匙串")
                        } catch { app.notice("请核对数字 AppID 与钥匙串权限") }
                    }
                }.disabled(saving).padding(10).bubble()
            }
            Text("更换 AppID 会解绑原账号并移除本机 115 目录记录。扫码仅支持个人文件，不含分享接收。")
                .font(.caption).foregroundStyle(Ink.secondary)
        }
    }
    func login() async {
        guard !saving, let drive, !app.drives.contains(drive), let provider = Drives.all.first(where:{ $0.drive == drive }) else { return }
        for await state in provider.startQRLogin() {
            guard !Task.isCancelled else { return }
            switch state {
            case .unavailable(let reason): authorization.close(); error = reason
            case .code(let text,let link):
                let filter = CIFilter.qrCodeGenerator()
                filter.message = Data(text.utf8)
                filter.correctionLevel = "M"
                guard let ci = filter.outputImage, let cg = CIContext().createCGImage(ci,from:ci.extent) else { error = "无法生成二维码"; return }
                qr = UIImage(cgImage:cg)
                appLink = link
            case .success:
                authorization.close()
                Motion.celebrate.fire()
                withAnimation(Motion.success) { success = true }
                try? await Task.sleep(for:.milliseconds(700))
                if !Task.isCancelled { app.bound() }
            }
        }
    }
    func close() { withAnimation(Motion.stage) { app.pending = nil; app.binding = false; app.drives = Drives.bound } }
}
