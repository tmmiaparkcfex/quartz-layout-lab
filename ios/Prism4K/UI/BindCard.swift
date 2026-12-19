import SwiftUI
import CoreImage.CIFilterBuiltins
import UIKit

private extension Drive {
    var design: (Int,String) {
        switch self {
        case .aliyun: (0x457CFF,"cloud.fill")
        case .quark: (0x8768FF,"circle.hexagongrid.fill")
        case .pan115: (0x16A7DB,"square.stack.3d.up.fill")
        case .baidu: (0x3866F6,"cloud.circle.fill")
        case .mobile_cloud: (0x12AD90,"icloud.fill")
        case .tianyi_cloud: (0xF9744A,"cloud.sun.fill")
        case .pan123: (0x5773EF,"square.3.layers.3d")
        case .uc: (0xED903F,"bolt.circle.fill")
        case .xunlei: (0x1B9FDF,"bolt.horizontal.fill")
        case .pikpak: (0xB361E4,"shippingbox.fill")
        case .openlist: (0x279DAB,"server.rack")
        case .magnet: (0x6199DD,"link")
        }
    }
}

struct PassFace: View {
    let drive: Drive
    let active: Bool
    let needed: Bool
    var body: some View {
        let color = Color(rgb:drive.design.0)
        let accent = needed ? Ink.gold : color
        VStack(alignment:.leading,spacing:8) {
            HStack(spacing:7) {
                Image(systemName:drive.design.1).font(.system(size:15,weight:.semibold))
                    .frame(width:27,height:27).background(.white.opacity(0.14),in:Circle())
                Text(drive.name).font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.72)
                Spacer(minLength:0)
            }
            HStack(spacing:5) {
                Circle().fill(active ? Ink.green : (needed ? Ink.gold:.white.opacity(0.55))).frame(width:6,height:6)
                Text(needed ? "订阅源需要":(active ? "已授权":drive.caption))
                    .font(.caption2.weight(.semibold)).foregroundStyle(needed ? Ink.gold:.white.opacity(0.87))
                    .lineLimit(1).minimumScaleFactor(0.78)
                Spacer(minLength:0)
                Image(systemName:"arrow.up.right").font(.caption2.weight(.medium))
            }
            if drive.requiresApp {
                Text("可通过 OpenList 挂载或自备开放平台应用").font(.caption2)
                    .foregroundStyle(.white.opacity(0.88)).lineLimit(2).minimumScaleFactor(0.8)
            }
        }.padding(.horizontal,11).frame(height:drive.requiresApp ? 112:76)
            .background {
                ZStack {
                    LinearGradient(colors:[color.opacity(0.92),color.opacity(0.40),Ink.black.opacity(0.88)],
                                   startPoint:.topLeading,endPoint:.bottomTrailing)
                    Circle().strokeBorder(.white.opacity(0.10),lineWidth:14).frame(width:110).offset(x:58,y:-30)
                    LinearGradient(colors:[.white.opacity(0.18),.clear,.white.opacity(0.06)],
                                   startPoint:.topLeading,endPoint:.bottom)
                }
            }.continuous(18)
            .overlay(RoundedRectangle(cornerRadius:18,style:.continuous).strokeBorder(needed ? Ink.gold:.white.opacity(0.23),lineWidth:needed ? 1.6:0.7))
            .shadow(color:accent.opacity(needed ? 0.4:0.18),radius:5,y:3)
    }
}

/// Compact liquid-glass QR box (304 × 376 pt). No raw URLs, tokens or device
/// links are ever printed under the QR code.
struct BindCard: View {
    @EnvironmentObject var app: Cinema
    @State private var drive: Drive?
    @State private var clientID = ""
    @State private var secret = ""
    @State private var address = ""
    @State private var challenge: String?
    @State private var appLink: URL?
    @State private var qrImage: UIImage?
    @StateObject private var authorization = OfficialAuthorization()
    @State private var message = ""
    @State private var pending = false
    @State private var loginGeneration = UUID()
    @State private var operation: Task<Void,Never>?
    @State private var path: [DriveNode] = []
    @State private var items: [DriveNode] = []
    @State private var loaded = false
    @State private var filter = ""
    @State private var showMore = false
    @State private var appeared = false

    private var qrKey: String { "\(loginGeneration)|\(drive?.rawValue ?? "")|\(challenge ?? "")|\(appLink?.absoluteString ?? "")" }
    private var primaryDrives: [Drive] { Drive.primaryChinese }
    private var secondaryDrives: [Drive] { Drive.secondaryGateways }

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial).opacity(0.86).ignoresSafeArea()
                .onTapGesture { close() }
            if let drive {
                if app.drives.contains(drive) {
                    foldersPane(drive)
                } else if drive == .openlist {
                    openListBox(drive)
                } else {
                    scannerBox(drive).id(drive)
                }
            } else {
                front.padding(16).frame(maxWidth:382,maxHeight:690)
                    .pane(32,heavy:true).iridescent(32)
                    .transition(.scale(scale:0.92).combined(with:.opacity))
            }
        }
        .animation(.spring(response:0.34,dampingFraction:0.78),value:drive)
        .animation(.spring(response:0.36,dampingFraction:0.78),value:showMore)
        .keyboardHost()
        .onAppear {
            appeared = true
            if let initial = app.initialDrive { app.initialDrive = nil; flip(initial) }
        }
        .onChange(of:app.initialDrive) { next in
            if let next { app.initialDrive = nil; flip(next) }
        }
        .onDisappear { stop() }
        .accessibilityAddTraits(.isModal)
    }

    // MARK: Hub

    private var front: some View {
        let shelf = app.driveShelf
        return VStack(alignment:.leading,spacing:12) {
            HStack(spacing:10) {
                VStack(alignment:.leading,spacing:3) {
                    Text("个人网盘").font(.system(size:25,weight:.bold))
                    Text("仅限本人授权 · 凭证只存本机钥匙串").font(.caption).foregroundStyle(Ink.secondary)
                }
                Spacer(minLength:0)
                Button { close() } label: { Image(systemName:"xmark").iconButton(36) }
                    .accessibilityLabel("暂不绑定").accessibilityIdentifier("bindClose")
            }
            ScrollView {
                VStack(spacing:10) {
                    LazyVGrid(columns:[GridItem(.flexible(),spacing:10),GridItem(.flexible(),spacing:10)],spacing:10) {
                        ForEach(Array(primaryDrives.enumerated()),id:\.element) { index, item in
                            Button { flip(item) } label: {
                                PassFace(drive:item,active:app.drives.contains(item),needed:shelf.required.contains(item))
                            }.accessibilityLabel(item.name).accessibilityIdentifier("drive"+String(index))
                        }
                    }
                    Button {
                        Motion.magneticTick.fire()
                        withAnimation(Motion.pop) { showMore.toggle() }
                    } label: {
                        HStack(spacing:6) {
                            Image(systemName:"globe").font(.caption)
                            Text(Drive.moreLabel).font(.caption.weight(.semibold)).lineLimit(2).minimumScaleFactor(0.8)
                            Spacer(minLength:0)
                            Image(systemName:"chevron.down").font(.caption2)
                                .rotationEffect(.degrees(showMore ? 180:0))
                        }.foregroundStyle(Ink.secondary).padding(.horizontal,12).frame(height:38)
                            .background(Capsule().fill(.white.opacity(0.055)).overlay(Capsule().strokeBorder(Ink.rim,lineWidth:0.5)))
                    }.accessibilityIdentifier("moreGateways")
                    if showMore {
                        LazyVGrid(columns:[GridItem(.flexible(),spacing:10),GridItem(.flexible(),spacing:10)],spacing:10) {
                            ForEach(Array(secondaryDrives.enumerated()),id:\.element) { offset, item in
                                Button { flip(item) } label: {
                                    PassFace(drive:item,active:app.drives.contains(item),needed:shelf.required.contains(item))
                                }.accessibilityLabel(item.name).accessibilityIdentifier("drive"+String(primaryDrives.count+offset))
                            }
                        }.transition(.scale(scale:0.94,anchor:.top).combined(with:.opacity))
                    }
                }.padding(.vertical,2)
            }.scrollDismissesKeyboard(.interactively).scrollIndicators(.visible)
        }
    }

    // MARK: Compact 304×376 liquid glass QR box

    private func scannerBox(_ drive: Drive) -> some View {
        let color = Color(rgb:drive.design.0)
        return VStack(spacing:10) {
            HStack(spacing:8) {
                Button { flip(nil) } label: { Image(systemName:"chevron.left").iconButton(30) }.accessibilityLabel("返回列表").accessibilityIdentifier("driveBack")
                Image(systemName:drive.design.1).font(.system(size:16,weight:.semibold))
                    .frame(width:32,height:32).background(color.gradient,in:Circle())
                VStack(alignment:.leading,spacing:1) {
                    Text(drive.name).font(.system(size:17,weight:.bold))
                    Text(drive.accessMode == .qr ? "安全扫码登录":"开放平台授权").font(.caption2).foregroundStyle(Ink.secondary)
                }
                Spacer(minLength:0)
                Button { close() } label: {
                    Image(systemName:"xmark").font(.system(size:13,weight:.bold))
                        .frame(width:30,height:30).background(.white.opacity(0.10),in:Circle())
                        .overlay(Circle().strokeBorder(Ink.rim,lineWidth:0.6))
                }.accessibilityLabel("关闭扫码").accessibilityIdentifier("qrClose")
            }
            if drive.accessMode != .qr && challenge == nil {
                Text("使用本人获批的开放平台应用").font(.caption)
                TextField("应用 ID",text:$clientID).autocorrectionDisabled().textInputAutocapitalization(.never).padding(10).pane(12).accessibilityIdentifier("platformID")
                if drive != .pan115 { SecureField("应用密钥",text:$secret).padding(10).pane(12) }
                if !message.isEmpty { Text(message).font(.caption).foregroundStyle(Ink.gold) }
            } else {
            ZStack {
                RoundedRectangle(cornerRadius:20,style:.continuous)
                    .fill(.white)
                    .frame(width:214,height:214)
                    .shadow(color:color.opacity(0.38),radius:18).shadow(color:.black.opacity(0.35),radius:12,y:8)
                if let qrImage {
                    Image(uiImage:qrImage).interpolation(.none).resizable().scaledToFit()
                        .frame(width:196,height:196).continuous(12)
                        .accessibilityIdentifier("qrImage").accessibilityLabel("\(drive.name) 登录二维码")
                } else {
                    VStack(spacing:10) {
                        if pending { ProgressView().tint(.black) }
                        else { Image(systemName:"qrcode").font(.system(size:42,weight:.light)).foregroundStyle(.black.opacity(0.55)) }
                        Text(message.isEmpty ? "正在获取二维码…":message).font(.caption2).foregroundStyle(.black.opacity(0.62))
                            .lineLimit(2).multilineTextAlignment(.center).padding(.horizontal,12)
                    }
                }
            }.frame(width:214,height:214)
            }
            Button(drive.accessMode == .client ? "验证并绑定" : challenge == nil && drive.accessMode != .qr ? "获取授权码" : "刷新二维码") { login(drive) }.accessibilityIdentifier("qrRefresh").foregroundStyle(Ink.cyan)
            if let short = shortCode(challenge) {
                Text("设备码 \(short)").font(.caption2.monospaced()).foregroundStyle(Ink.secondary)
                    .padding(.horizontal,9).frame(height:22).background(.white.opacity(0.08),in:Capsule())
                    .privacySensitive()
            }
            if qrImage != nil { Text("请用 \(drive.name) App 扫一扫").font(.system(size:14,weight:.semibold))
                .foregroundStyle(Ink.primary).lineLimit(1).minimumScaleFactor(0.8) }
            if let target = appLink, drive.acceptsAuthorization(target) {
                Button {
                    if !authorization.show(target,drive:drive) { message = "无法打开官方授权页，请重试" }
                } label: {
                    Text("跳转官方 App 确认").font(.caption.bold()).padding(.horizontal,12).frame(height:28)
                        .background(Capsule().fill(.white.opacity(0.10)).overlay(Capsule().strokeBorder(Ink.rim,lineWidth:0.5)))
                }.accessibilityIdentifier("qrOpenApp")
            } else if !message.isEmpty && qrImage != nil {
                Text(message).font(.caption2).foregroundStyle(Ink.gold).lineLimit(2).multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal,16).padding(.vertical,14)
        .frame(width:316,height:442)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius:32,style:.continuous).fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius:32,style:.continuous).fill(LinearGradient(colors:[color.opacity(0.30),Ink.black.opacity(0.55)],startPoint:.topLeading,endPoint:.bottomTrailing))
                RadialGradient(colors:[color.opacity(0.32),.clear],center:.topLeading,startRadius:0,endRadius:170)
            }
        }
        .continuous(32)
        .overlay(RoundedRectangle(cornerRadius:32,style:.continuous).strokeBorder(Ink.rim,lineWidth:0.9).allowsHitTesting(false))
        .iridescent(32)
        .shadow(color:color.opacity(0.38),radius:22,y:12)
        .scaleEffect(appeared ? 1:0.86).opacity(appeared ? 1:0)
        .accessibilityElement(children:.contain).accessibilityIdentifier("qrBox")
        .task(id:qrKey) { [gen = loginGeneration] in await buildQR(drive,gen) }
        .simultaneousGesture(DragGesture(minimumDistance:10).onEnded { value in
            if value.translation.height > 64 || value.predictedEndTranslation.height > 150 { close() }
        })
        .onAppear {
            appeared = false
            withAnimation(.spring(response:0.32,dampingFraction:0.72)) { appeared = true }
        }
    }

    @MainActor private func buildQR(_ drive: Drive,_ gen: UUID) async {
        guard drive.acceptsCallback(gen,current:loginGeneration,selected:self.drive,cancelled:Task.isCancelled) else { return }
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-PrismUITest") { return }
        #endif
        qrImage = nil
        if let target = appLink {
            guard drive.acceptsAuthorization(target) else { message = "非受信任的授权地址"; return }
            qrImage = Self.renderQR(target.absoluteString)
        } else if drive == .pan115, let code = shortCode(challenge) {
            qrImage = Self.renderQR(code)
        }
    }

    static func renderQR(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by:CGAffineTransform(scaleX:10,y:10))
        let context = CIContext()
        guard let cg = context.createCGImage(scaled,from:scaled.extent) else { return nil }
        return UIImage(cgImage:cg)
    }

    private func shortCode(_ text: String?) -> String? {
        guard let value = text?.trimmingCharacters(in:.whitespacesAndNewlines), !value.isEmpty,
              !value.contains("://"), value.count <= 12 else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn:"-"))
        return value.unicodeScalars.allSatisfy { allowed.contains($0) } ? value : nil
    }

    // MARK: OpenList gateway box

    private func openListBox(_ drive: Drive) -> some View {
        VStack(spacing:10) {
            HStack(spacing:8) {
                Button { flip(nil) } label: { Image(systemName:"chevron.left").iconButton(30) }.accessibilityLabel("返回列表").accessibilityIdentifier("driveBack")
                Image(systemName:drive.design.1).font(.system(size:16,weight:.semibold))
                    .frame(width:32,height:32).background(Color(rgb:drive.design.0).gradient,in:Circle())
                VStack(alignment:.leading,spacing:1) {
                    Text(drive.name).font(.system(size:17,weight:.bold))
                    Text("自建 OpenList / AList 网关").font(.caption2).foregroundStyle(Ink.secondary)
                }
                Spacer(minLength:0)
                Button { close() } label: { Image(systemName:"xmark").iconButton(30) }
                    .accessibilityIdentifier("qrClose").accessibilityLabel("关闭")
            }
            TextField("https:// 或局域网 http:// 地址",text:$address).keyboardType(.URL)
                .padding(10).pane(12).accessibilityIdentifier("openListAddress")
            TextField("账号",text:$clientID).padding(10).pane(12)
            SecureField("密码或 Token",text:$secret).padding(10).pane(12)
            if !message.isEmpty { Text(message).font(.caption2).foregroundStyle(Ink.gold).lineLimit(2) }
            Button { login(drive) } label: {
                Text(pending ? "正在验证…":"验证并绑定").cta()
            }.disabled(pending || address.isEmpty).accessibilityIdentifier("startDriveLogin")
            Spacer(minLength:0)
        }
        .padding(16).frame(width:316,height:442)
        .background(.ultraThinMaterial).continuous(32).iridescent(32)
        .overlay(RoundedRectangle(cornerRadius:32,style:.continuous).strokeBorder(Ink.rim,lineWidth:0.9))
        .shadow(color:Color(rgb:drive.design.0).opacity(0.28),radius:18,y:10)
        .accessibilityIdentifier("qrBox")
    }

    // MARK: Bound folder browser

    private func foldersPane(_ drive: Drive) -> some View {
        VStack(spacing:12) {
            HStack(spacing:8) {
                Button { flip(nil) } label: { Image(systemName:"chevron.left").iconButton(30) }.accessibilityLabel("返回列表").accessibilityIdentifier("driveBack")
                Image(systemName:drive.design.1).font(.system(size:16,weight:.semibold))
                    .frame(width:32,height:32).background(Color(rgb:drive.design.0).gradient,in:Circle())
                Text(drive.name).font(.system(size:17,weight:.bold))
                Spacer(minLength:0)
                Button { close() } label: { Image(systemName:"xmark").iconButton(32) }
                    .accessibilityIdentifier("qrClose").accessibilityLabel("关闭")
            }
            HStack {
                TextField("搜索当前目录",text:$filter).padding(10).pane(12)
                Button("刷新") { browse(drive,path) }
                Button(drive == .openlist ? "解绑 / 重设地址" : "解绑",role:.destructive) { disconnect(drive) }
            }.font(.caption)
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    folders(drive)
                    if !message.isEmpty { Text(message).font(.caption).foregroundStyle(Ink.gold) }
                    if pending { ProgressView() }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }.scrollDismissesKeyboard(.interactively)
        }.padding(18).frame(maxWidth:.infinity,maxHeight:.infinity)
            .background(.ultraThinMaterial).continuous(32).iridescent(32)
            .overlay(RoundedRectangle(cornerRadius:32,style:.continuous).strokeBorder(Ink.rim,lineWidth:0.9))
            .shadow(color:Color(rgb:drive.design.0).opacity(0.28),radius:18,y:10)
            .accessibilityIdentifier("qrBox")
    }

    @ViewBuilder private func folders(_ drive: Drive) -> some View {
        Label("已授权 · 个人文件",systemImage:"checkmark.seal.fill").foregroundStyle(Ink.green).font(.caption.bold())
        if loaded {
            HStack {
                if !path.isEmpty {
                    Button { browse(drive,Array(path.dropLast())) } label: { Image(systemName:"chevron.left").iconButton(32) }
                }
                Text(path.last?.name ?? "根目录").lineLimit(1).font(.caption)
                Spacer()
                Text("\(items.filter { !$0.folder }.count) 部").font(.caption2).foregroundStyle(Ink.secondary)
            }
            Button { add(drive) } label: { Text("将当前目录影片加入片库").cta() }
                .disabled(pending || !items.contains { !$0.folder })
            LazyVStack(alignment:.leading,spacing:8) {
                ForEach(items.filter { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) }) { node in
                    Button {
                        if node.folder { browse(drive,path+[node]) }
                        else if let account = AccountStore.device.account(drive) {
                            close()
                            app.openDriveFile(drive,account.generation,node)
                        }
                    } label: {
                        Label(node.name,systemImage:node.folder ? "folder.fill":"film")
                            .lineLimit(2).frame(maxWidth:.infinity,alignment:.leading).padding(9).pane(12)
                    }.disabled(pending)
                }
            }
        } else if !pending {
            Button { browse(drive,[]) } label: { Text("浏览个人目录").cta() }
        }
    }
    private func disconnect(_ drive: Drive) {
        stop()
        let gen = loginGeneration
        operation = Task {
            guard drive.acceptsCallback(gen,current:loginGeneration,selected:self.drive,cancelled:Task.isCancelled) else { return }
            do {
                try await app.unbind(drive)
                guard gen == loginGeneration, self.drive == drive, !Task.isCancelled else { return }
                flip(drive == .openlist ? drive:nil)
            } catch {
                guard gen == loginGeneration, self.drive == drive, !Task.isCancelled else { return }
                message = "解绑未完成，请检查钥匙串权限"
            }
        }
    }

    private func stop() {
        loginGeneration = UUID()
        CinemaKeyboard.dismiss()
        operation?.cancel()
        operation = nil
        authorization.close()
        pending = false
        challenge = nil
        appLink = nil
        qrImage = nil
        message = ""
    }
    private func flip(_ next: Drive?) {
        stop()
        Motion.liquidMorph.fire()
        path = []; items = []; loaded = false
        clientID = ""; address = ""; secret = ""
        withAnimation(.spring(response:0.34,dampingFraction:0.78)) { drive = next }
        appeared = false
        filter = ""
        if let next, app.drives.contains(next) { browse(next,[]) }
        else if let next, next.accessMode == .qr { login(next) }
    }
    private func close() {
        stop()
        drive = nil; path = []; items = []; loaded = false
        secret = ""; address = ""; clientID = ""; filter = ""; showMore = false
        app.pending = nil
        app.initialDrive = nil
        withAnimation(Motion.stage) { app.binding = false; app.drives = Drives.bound }
    }
    private func login(_ drive: Drive) {
        stop()
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-PrismUITest") {
            // Deterministic layout-only QR for simulator screenshots. No
            // network call or credential is created by this preview.
            pending = false
            challenge = "Offline layout demonstration only"
            qrImage = Self.renderQR("Offline layout demonstration only")
            appLink = nil
            message = ""
            return
        }
        #endif
        let attempt: KitBridge
        do { attempt = try KitBridge.draft(drive,id:clientID,secret:secret,address:address) }
        catch {
            message = drive.accessMode == .qr ? "扫码登录初始化失败，请重试" :
                "请核对官方应用配置或 HTTPS / 局域网 HTTP 网关地址和账号"
            return
        }
        pending = true
        let gen = loginGeneration
        operation = Task {
            guard drive.acceptsCallback(gen,current:loginGeneration,selected:self.drive,cancelled:Task.isCancelled) else { return }
            defer {
                if gen == loginGeneration, self.drive == drive, !Task.isCancelled {
                    pending = false
                    authorization.close()
                }
            }
            for await state in attempt.login() {
                guard gen == loginGeneration, self.drive == drive, !Task.isCancelled else { return }
                switch state {
                case .unavailable: challenge = nil; appLink = nil; qrImage = nil; message = "无法验证授权，请重新获取或检查开放平台配置"; return
                case .code(let text,let url):
                    qrImage = nil
                    if let url, !drive.acceptsAuthorization(url) {
                        challenge = nil; appLink = nil; message = "非受信任的授权地址"; return
                    }
                    challenge = text
                    appLink = url
                case .success:
                    do {
                        try AccountStore.device.commit(attempt)
                        secret = ""
                        app.drives = Drives.bound
                        Motion.celebrate.fire()
                        if let next = app.pending {
                            app.pending = nil
                            close()
                            withAnimation(Motion.stage) { app.playing = next }
                        } else {
                            browse(drive,[])
                        }
                    } catch { message = "授权未保存，请重试" }
                    return
                }
            }
            if gen == loginGeneration, self.drive == drive, !Task.isCancelled { message = "授权未完成，请重新获取" }
        }
    }
    private func browse(_ drive: Drive,_ next: [DriveNode]) {
        stop()
        pending = true
        let gen = loginGeneration
        operation = Task {
            guard drive.acceptsCallback(gen,current:loginGeneration,selected:self.drive,cancelled:Task.isCancelled) else { return }
            defer { if gen == loginGeneration, self.drive == drive, !Task.isCancelled { pending = false } }
            do {
                let client = try AccountStore.device.session(drive)
                let rows = try await client.directory(next.last?.id)
                guard gen == loginGeneration, self.drive == drive, !Task.isCancelled else { return }
                path = next; items = rows; loaded = true; filter = ""
            } catch {
                if gen == loginGeneration, self.drive == drive, !Task.isCancelled {
                    app.drives = Drives.bound
                    message = "目录读取失败，请检查授权或网络"
                }
            }
        }
    }
    private func add(_ drive: Drive) {
        stop()
        guard let account = AccountStore.device.account(drive) else { message = "请重新授权"; return }
        var c = Connection(kind:.local)
        c.personal = drive
        c.accountGeneration = account.generation
        c.address = path.last?.id ?? ""
        c.enrich = false
        pending = true
        let gen = loginGeneration
        operation = Task {
            guard drive.acceptsCallback(gen,current:loginGeneration,selected:self.drive,cancelled:Task.isCancelled) else { return }
            defer { if gen == loginGeneration, self.drive == drive, !Task.isCancelled { pending = false } }
            do {
                try await app.add(c)
                guard gen == loginGeneration, self.drive == drive, !Task.isCancelled else { return }
                close()
            } catch {
                if gen == loginGeneration, self.drive == drive, !Task.isCancelled {
                    app.drives = Drives.bound
                    message = "导入失败，请检查目录、文件与访问权限"
                }
            }
        }
    }
}
