import SwiftUI
import UniformTypeIdentifiers
import CoreImage.CIFilterBuiltins

struct Garage: View {
    @EnvironmentObject var app: Cinema
    let portal: Namespace.ID
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:24) {
                HStack {
                    Text("片库").font(Ink.hero).tracking(-0.6)
                    Spacer()
                    Button {
                        Motion.cinemaStage.fire()
                        withAnimation(Motion.stage) { app.adding = true }
                    } label: { Label("添加来源",systemImage:"plus").font(Ink.card).padding(12).bubble() }
                }.padding(.horizontal,20)
                ScrollView(.horizontal) {
                    HStack(spacing:12) {
                        ForEach(app.connections) { c in
                            let count = app.library.values.filter { $0.source == c.id }.count
                            VStack(alignment:.leading,spacing:12) {
                                HStack {
                                    Image(systemName:c.kind.icon).font(.title2).foregroundStyle(Ink.cyan)
                                    Text(c.label).font(Ink.card)
                                    Spacer()
                                    if app.online.contains(c.id) { Pulse() }
                                    else { Text("离线").font(Ink.badge) }
                                }
                                Text("\(count) 部").font(Ink.section)
                                Text("私库原生直连 · 免验片").font(Ink.card).foregroundStyle(Ink.secondary)
                                Button("移除本机连接") { app.remove(c.id) }.font(.caption).foregroundStyle(Ink.secondary)
                            }.padding(18).frame(width:210).pane()
                        }
                    }.padding(.horizontal,20)
                }.scrollIndicators(.hidden)
                if app.connections.isEmpty {
                    VStack(spacing:20) {
                        Image(systemName:"film.stack").font(.system(size:56,weight:.thin)).foregroundStyle(Ink.cyan)
                        Text("从自己的媒体库开始").font(Ink.section)
                        Text("连接家中的服务器，或从「文件」选择影片。\n私库直连，无需绑定网盘。")
                            .font(Ink.card).foregroundStyle(Ink.secondary).multilineTextAlignment(.center)
                    }.frame(maxWidth:.infinity).padding(.vertical,56).pane(30).padding(.horizontal,20)
                }
                LazyVGrid(columns:[GridItem(.adaptive(minimum:116),spacing:12)],spacing:20) {
                    ForEach(app.wall) { m in Tile(movie:m,portal:portal,key:"library"+m.id) }
                }.padding(.horizontal,20)
            }.padding(.top,20).padding(.bottom,108)
        }.refreshable { await app.refreshLibraries() }
    }
}

struct AddSource: View {
    @EnvironmentObject var app: Cinema
    @State private var kind: Connection.Kind?
    @State private var entry = Connection(kind:.local)
    @State private var picking = false
    @State private var status = ""
    @State private var task: Task<Void,Never>?
    @State private var folder = false
    var body: some View {
        ZStack(alignment:.bottom) {
            Color(rgb:0x040508).opacity(0.68).ignoresSafeArea().onTapGesture { close() }
            VStack(spacing:18) {
                HStack {
                    Text(kind?.rawValue ?? "添加来源").font(Ink.section)
                    Spacer()
                    Button { close() } label: { Image(systemName:"xmark").iconButton() }
                }
                if let kind {
                    if kind == .local {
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
                        ForEach(Connection.Kind.allCases,id:\.self) { value in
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
            }.padding(20).pane(30,heavy:true).padding(12).transition(.move(edge:.bottom))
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
            catch PrismError.reauthorize { app.drives = Drives.bound; status = "授权已失效，请重新扫码" }
            catch { if !Task.isCancelled { status = "连接未完成，请核对地址、权限和凭据" } }
        }
    }
    func close() { task?.cancel(); withAnimation(Motion.stage) { app.adding = false } }
}

struct Profile: View {
    @EnvironmentObject var app: Cinema
    let portal: Namespace.ID
    @AppStorage("cleanup") private var cleanup = true
    @AppStorage("intro") private var intro = false
    @AppStorage("night") private var night = false
    @AppStorage("subtitle") private var language = "zh,chi,zho"
    @AppStorage("magnet") private var magnet = true
    @State private var endpoint = ""
    @State private var clientID = ""
    @State private var server = ""
    @State private var magnetStatus = ""
    @State private var check = UUID()
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:20) {
                VStack(alignment:.leading,spacing:18) {
                    Text("我的").font(Ink.hero).tracking(-0.6)
                    VStack(alignment:.leading,spacing:16) {
                        HStack {
                            Label("4K 引擎",systemImage:"triangle").font(Ink.section)
                            Spacer()
                            Button("绑定网盘") { withAnimation(Motion.stage) { app.binding = true } }.padding(10).bubble()
                        }
                        if app.drives.isEmpty { Text("尚未绑定 · 私库可直接播放").foregroundStyle(Ink.secondary) }
                        ForEach(app.drives,id:\.self) { drive in
                            HStack {
                                Pulse()
                                Text(drive.name+" · 已授权")
                                Spacer()
                                if drive == .pan115 {
                                    Button("解绑") {
                                        Task {
                                            await Pan115Provider.logout()
                                            for c in app.connections where c.pan { app.remove(c.id) }
                                            app.drives = Drives.bound
                                        }
                                    }.foregroundStyle(Ink.secondary)
                                }
                            }
                        }
                        HStack {
                            TextField("115 AppID · 需官方获批",text:$clientID)
                                .keyboardType(.numberPad).padding(12).pane(14)
                            Button("保存") {
                                Task {
                                    do {
                                        let id = clientID.trimmingCharacters(in:.whitespacesAndNewlines)
                                        let changed = id != Pan115Provider.appID
                                        try await Pan115Provider.configure(id)
                                        if changed {
                                            for c in app.connections where c.pan { app.remove(c.id) }
                                            app.drives = Drives.bound
                                        }
                                        app.notice(id.isEmpty ? "已移除 115 AppID":"AppID 已存入本机钥匙串")
                                    } catch { app.notice("请核对数字 AppID 与钥匙串权限") }
                                }
                            }.padding(10).bubble()
                        }
                        Text("更换 AppID 会解绑原账号及本机 115 目录。扫码授权仅支持个人文件，不含分享接收。")
                            .font(.caption).foregroundStyle(Ink.secondary)
                        Text(String(format:"已为您自动清理临时缓存 %.1f GB\n当前应用缓存占用 %.1f MB",Double(app.reclaimed)/1e9,Double(app.occupied)/1e6))
                            .font(.system(size:16,weight:.medium)).monospacedDigit().lineSpacing(5)
                        Toggle("退播清理本应用临时文件",isOn:$cleanup)
                        Text("仅限本应用创建并核验归属的临时项，不处理其他文件。").font(.caption).foregroundStyle(Ink.secondary)
                    }.padding(20).pane(26)
                    VStack(spacing:16) {
                        Toggle("默认跳过片头",isOn:$intro)
                        Toggle("深夜人声增强",isOn:$night)
                        HStack {
                            Text("字幕偏好")
                            Spacer()
                            TextField("语言代码",text:$language).multilineTextAlignment(.trailing).frame(width:140)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                        }
                        Toggle("磁力流式兜底",isOn:$magnet)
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
                    }.padding(20).pane()
                    VStack(alignment:.leading,spacing:12) {
                        Text("影片服务").font(Ink.section)
                        TextField("HTTPS 根地址（含 /api/v1）",text:$endpoint).padding(12).pane(16)
                            .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                        Button("保存并刷新") {
                            guard (try? PrismAPI(base:endpoint).request("home")) != nil else { app.notice("请输入 HTTPS 服务或可信本机/局域网地址"); return }
                            UserDefaults.standard.set(endpoint,forKey:"service")
                            check = UUID()
                            Task { await app.refresh(); app.notice(app.offline ? "暂未连接影片服务":"片库已同步") }
                        }.padding(12).bubble()
                        Text("Prism 4K · 0.3.0  /  内测版 · 更新检查未接通").font(.caption).foregroundStyle(Ink.secondary)
                    }.padding(20).pane()
                }.padding(.horizontal,20).font(Ink.card)
                Rail(shelf:Shelf(id:"watch",title:"我的片单",items:app.catalogue.filter { app.favorites.contains($0.id) }),portal:portal)
            }.padding(.top,20).padding(.bottom,110)
        }.onAppear {
            endpoint = app.api.base
            clientID = Pan115Provider.appID
            server = UserDefaults.standard.string(forKey:"torrServer") ?? ""
        }.tint(Ink.green)
    }
}

struct BindCard: View {
    @EnvironmentObject var app: Cinema
    @State private var drive: Drive?
    @State private var qr: UIImage?
    @State private var appLink: URL?
    @StateObject private var authorization = OfficialAuthorization()
    @State private var success = false
    @State private var error: String?
    private let drives: [Drive] = [.mobile_cloud,.tianyi_cloud,.quark,.pan115]
    var body: some View {
        ZStack(alignment:.bottom) {
            Color(rgb:0x040508).opacity(0.68).ignoresSafeArea().onTapGesture { close() }
            ZStack {
                front.opacity(drive == nil ? 1:0).allowsHitTesting(drive == nil)
                back.rotation3DEffect(.degrees(180),axis:(x:0,y:1,z:0)).opacity(drive == nil ? 0:1).allowsHitTesting(drive != nil)
            }.padding(20).frame(maxWidth:.infinity).frame(height:540).pane(32,heavy:true)
                .rotation3DEffect(.degrees(drive == nil ? 0:180),axis:(x:0,y:1,z:0),perspective:0.65)
                .padding(12).transition(.move(edge:.bottom))
        }.task(id:drive) { await login() }
            .onDisappear { authorization.close() }
    }
    var front: some View {
        VStack(alignment:.leading,spacing:20) {
            Text("绑定个人网盘").font(.system(size:25,weight:.bold))
            Text("仅在本机保存授权 · 官方通道开放后可用转存与自洁").font(Ink.card).foregroundStyle(Ink.secondary)
            LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],spacing:12) {
                ForEach(drives.indices,id:\.self) { i in
                    Button {
                        Motion.liquidMorph.fire()
                        withAnimation(Motion.liquid) { drive = drives[i] }
                    } label: {
                        VStack(spacing:12) {
                            Image(systemName:["cloud.fill","cloud.sun.fill","circle.hexagongrid.fill","square.stack.3d.up.fill"][i]).font(.largeTitle)
                            Text(drives[i].name).font(Ink.card)
                            Tag(["待合作授权","待合作授权","待合作授权","个人文件"][i],[Ink.green,Ink.cyan,Ink.gold,Color(rgb:0xBF5AF2)][i])
                        }.frame(maxWidth:.infinity).frame(height:136).pane(18)
                    }
                }
            }
            Button("暂不绑定") { close() }.frame(maxWidth:.infinity)
        }
    }
    var back: some View {
        VStack(spacing:24) {
            Text(drive?.name ?? "").font(Ink.section)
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
            } else { ProgressView() }
            if !success {
                Button("返回") {
                    Motion.liquidMorph.fire()
                    authorization.close()
                    withAnimation(Motion.liquid) { drive = nil; qr = nil; appLink = nil; error = nil }
                }.padding().bubble()
            }
        }
    }
    func login() async {
        guard let drive, let provider = Drives.all.first(where:{ $0.drive == drive }) else { return }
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
