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
    @State private var advanced = false
    @State private var api = false
    @State private var clientName = "Prism"
    @State private var confirmed = false
    var body: some View {
        ZStack(alignment:.bottom) {
            Color(rgb:0x040508).opacity(0.30).ignoresSafeArea().onTapGesture { close() }
            ScrollView {
            VStack(spacing:18) {
                HStack {
                    if kind != nil {
                        Button {
                            task?.cancel(); kind = nil; status = ""; entry = Connection(kind:.local)
                            advanced = false; api = false; confirmed = false
                        } label: { Image(systemName:"chevron.left").iconButton() }.accessibilityLabel("返回来源列表").accessibilityIdentifier("sourceBack")
                    }
                    Text(kind?.rawValue ?? "添加来源").font(Ink.section)
                    Spacer()
                    Button { close() } label: { Image(systemName:"xmark").iconButton() }.accessibilityIdentifier("sourceClose")
                }
                if let kind {
                    if kind == .tvbox { tvFields }
                    else if kind == .local {
                        Button { folder = false; picking = true } label: { Label("从「文件」选片",systemImage:"film").cta() }
                        Button { folder = true; picking = true } label: { Label("打开目录",systemImage:"folder").padding().bubble() }
                        if Pan115Provider().bound {
                            Button("导入 115 根目录") {
                                entry.pan = true
                                entry.address = ""
                                connect(entry)
                            }.padding().bubble()
                        }
                        driveLink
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
                            }.accessibilityIdentifier(value == .tvbox ? "sourceTVBox":"source-"+value.rawValue)
                        }
                    }
                    if app.addingChoices == nil { driveLink }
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
    private var driveLink: some View {
        Button {
            close()
            app.initialDrive = nil
            app.binding = true
        } label: {
            Label("个人网盘扫码 / OpenList",systemImage:"cloud").font(.subheadline.weight(.medium))
                .foregroundStyle(Ink.secondary).frame(maxWidth:.infinity,minHeight:44)
        }.accessibilityIdentifier("personalDrives")
    }
    var tvFields: some View {
        VStack(spacing:10) {
            TextField("订阅地址、JSON 或 M3U",text:$entry.address,axis:.vertical)
                .accessibilityIdentifier("subscriptionInput")
                .lineLimit(2...4).padding(12).pane(16).textInputAutocapitalization(.never).autocorrectionDisabled()
            Text("苹果 CMS · T4 HTTP · 声明式 JS · M3U · JSON。安卓 JAR 不支持；导入后将自动去重合并直播频道。仅添加信任的订阅，HTTP 明文可能被篡改。").font(.caption).foregroundStyle(Ink.secondary)
            CrystalToggle("仅保留 4K 片源",isOn:$require4K).accessibilityIdentifier("filter4K")
            CrystalToggle("使用 TMDB 海报与在线字幕",isOn:$enrich)
            Button {
                entry.require4K = require4K; entry.enrich = enrich
                connect(entry)
            } label: { Text("导入订阅源").cta() }.disabled(entry.address.isEmpty).accessibilityIdentifier("importSubscription")
        }
    }
    func fields(_ type: Connection.Kind) -> some View {
        let server = type == .emby || type == .jellyfin
        let user = type == .smb || type == .dav || (server && !api)
        return VStack(spacing:12) {
            TextField(type == .smb ? "主机/共享名/目录" : "服务器地址（可含服务路径）",text:$entry.address).keyboardType(.URL).padding().pane(16).accessibilityIdentifier("serverAddress")
                .onChange(of:entry.address) { _ in confirmed = false }
            if user { TextField("用户名",text:$entry.username).padding().pane(16).accessibilityIdentifier("serverUser") }
            SecureField(user ? "密码" : "专用 API Token",text:$entry.secret).padding().pane(16)
            if server {
                DisclosureGroup("高级选项",isExpanded:$advanced) {
                    CrystalToggle("使用专用 API Token",isOn:$api).accessibilityIdentifier("apiMode").onChange(of:api) { _ in entry.secret = "" }
                    TextField("本客户端名称",text:$clientName).padding().pane(16)
                }
                Text("登录后仅将令牌和用户编号存入本机钥匙串，不保存登录密码。").font(.caption).foregroundStyle(Ink.secondary)
            }
            if entry.address.trimmingCharacters(in:.whitespaces).lowercased().hasPrefix("http://") {
                CrystalToggle("知悉 HTTP 明文传输风险，仍要连接",isOn:$confirmed)
            }
            Button {
                entry.confirmedHTTP = confirmed
                entry.clientName = clientName
                connect(entry)
                if server { entry.secret = ""; entry.username = "" }
            } label: { Text("连接媒体库").cta() }
        }.autocorrectionDisabled().textInputAutocapitalization(.never)
    }
    func connect(_ value: Connection) {
        task?.cancel()
        status = "正在连接…"
        task = Task {
            do {
                var draft = value
                try await draft.authorize(api:api)
                try Task.checkCancellation()
                try await app.add(draft)
            }
            catch let failure as MediaServerError { if !Task.isCancelled { status = failure.reason } }
            catch is CancellationError { return }
            catch let issue as SubscriptionNetworkIssue { status = issue.message }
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

struct MoreSettings: View {
    @EnvironmentObject var app: Cinema
    @AppStorage("intro") private var intro = false
    @AppStorage("subtitle") private var language = SubtitleLanguage.chinese.rawValue
    @State private var expanded = false
    @State private var custom = ""
    var body: some View {
        ZStack(alignment:.bottom) {
            Color.black.opacity(0.52).ignoresSafeArea().onTapGesture { close() }
            VStack(spacing:12) {
                VStack(spacing:10) {
                    Capsule().fill(Ink.secondary).frame(width:44,height:4)
                    HStack {
                        Text("更多设置").font(Ink.section)
                        Spacer()
                        Button(action:close) { Image(systemName:"xmark").iconButton(38) }
                            .accessibilityIdentifier("advancedClose")
                    }
                }.contentShape(Rectangle()).gesture(DragGesture().onEnded { v in
                    if v.translation.height > 55 { close() }
                })
                ScrollView {
                    VStack(alignment:.leading,spacing:16) {
                        playback
                        commentSource
                        credits
                    }.padding(.bottom,24).font(Ink.card)
                }.scrollDismissesKeyboard(.interactively)
            }.padding(16).frame(maxHeight:680).background(Ink.black.opacity(0.75))
                .pane(30,heavy:true).iridescent(30).padding(12)
        }.keyboardHost().accessibilityAddTraits(.isModal)
            .autocorrectionDisabled().textInputAutocapitalization(.never).tint(Ink.cyan)
    }
    private func close() { CinemaKeyboard.dismiss(); withAnimation(Motion.stage) { app.showSettings = false } }
    private func save() {
        CinemaKeyboard.dismiss()
        let value = custom.trimmingCharacters(in:.whitespacesAndNewlines)
        if !value.isEmpty {
            guard let url = BuiltInTVBoxImporter.webURL(value), url.query == nil else {
                app.notice("请填写 HTTPS 或局域网根地址"); return
            }
        }
        do {
            try Vault.store(value,"danmu")
            withAnimation(Motion.pop) { expanded = false }
            app.notice("弹幕源设置已保存")
        } catch { app.notice("钥匙串写入失败") }
    }
    private var playback: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("播放与字幕").font(Ink.section)
            CrystalToggle("默认跳过片头",isOn:$intro)
            Text("字幕语言").font(.subheadline).foregroundStyle(Ink.secondary)
            Switcher(choices:SubtitleLanguage.allCases.map(\.title),index:Binding(
                get:{ SubtitleLanguage.allCases.firstIndex { $0.rawValue == language } ?? 0 },
                set:{ language = SubtitleLanguage.allCases[$0].rawValue }
            ))
        }.padding(16).aurora(Ink.cyan.opacity(0.5))
    }
    private var commentSource: some View {
        VStack(alignment:.leading,spacing:10) {
            Button {
                CinemaKeyboard.dismiss()
                if !expanded { custom = Vault.read(String.self,"danmu") ?? "" }
                withAnimation(Motion.pop) { expanded.toggle() }
            } label: {
                HStack(spacing:6) {
                    Text("自定义弹幕源（优酷/芒果扩展）").lineLimit(1).minimumScaleFactor(0.75)
                    Spacer(minLength:0)
                    Image(systemName:"chevron.right").foregroundStyle(Ink.violet)
                        .rotationEffect(.degrees(expanded ? 90:0))
                }.frame(minHeight:44).contentShape(Rectangle())
            }.accessibilityIdentifier("expandDanmu")
            if expanded {
                TextField("danmu_api / 弹弹play v2 根地址",text:$custom).keyboardType(.URL)
                    .padding(12).pane(14).accessibilityIdentifier("danmuInput")
                Text("仅向信任的扩展发送片名和集数。地址保存在本机钥匙串，留空保存可关闭扩展。")
                    .font(.caption).foregroundStyle(Ink.secondary)
                Button("保存弹幕源") { save() }.padding(10).bubble().accessibilityIdentifier("saveDanmu")
            }
        }.padding(.horizontal,16).padding(.vertical,8).aurora(Ink.violet.opacity(0.52))
    }
    private var credits: some View {
        VStack(alignment:.leading,spacing:10) {
            Text("关于 Prism · 4.6.0").font(Ink.section).foregroundStyle(.white)
            // Original, unaltered blue_short from https://www.themoviedb.org/about/logos-attribution
            Image("TMDBMark").renderingMode(.original).resizable().scaledToFit().frame(width:108)
                .accessibilityLabel("TMDB")
            Text("离线插画由 AI 创作，评分来自 TMDB 快照。")
            Text("This product uses the TMDB API but is not endorsed or certified by TMDB.")
        }.font(.caption).foregroundStyle(Ink.secondary).padding(16).aurora(Ink.cyan.opacity(0.35))
    }
}

struct CardTurn: ViewModifier {
    var angle: Double
    func body(content: Content) -> some View {
        content.rotation3DEffect(.degrees(angle),axis:(x:0,y:1,z:0),perspective:0.65)
    }
    static func from(_ angle: Double) -> AnyTransition {
        .modifier(active:CardTurn(angle:angle),identity:CardTurn(angle:0)).combined(with:.opacity)
    }
}
