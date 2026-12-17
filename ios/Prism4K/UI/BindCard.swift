import SwiftUI
import CoreImage.CIFilterBuiltins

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
        VStack(alignment:.leading,spacing:9) {
            HStack(spacing:7) {
                Image(systemName:drive.design.1).font(.system(size:16,weight:.semibold))
                    .frame(width:29,height:29).background(.white.opacity(0.14),in:Circle())
                Text(drive.name).font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.74)
                Spacer(minLength:0)
            }
            HStack(spacing:5) {
                Circle().fill(active ? Ink.green : (needed ? Ink.gold:.white.opacity(0.55))).frame(width:6,height:6)
                Text(needed ? "订阅源需要":(active ? "已授权":drive.caption))
                    .font(.caption2.weight(.semibold)).foregroundStyle(needed ? Ink.gold:.white.opacity(0.87))
                    .lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength:0)
                Image(systemName:"arrow.up.right").font(.caption2.weight(.medium))
            }
        }.padding(.horizontal,12).frame(height:80)
            .background {
                ZStack {
                    LinearGradient(colors:[color.opacity(0.94),color.opacity(0.42),Ink.black.opacity(0.9)],
                                   startPoint:.topLeading,endPoint:.bottomTrailing)
                    Circle().strokeBorder(.white.opacity(0.12),lineWidth:14).frame(width:120).offset(x:62,y:-34)
                    LinearGradient(colors:[.white.opacity(0.18),.clear,.white.opacity(0.06)],
                                   startPoint:.topLeading,endPoint:.bottom)
                }
            }.continuous(18)
            .overlay(RoundedRectangle(cornerRadius:18,style:.continuous).strokeBorder(needed ? Ink.gold:.white.opacity(0.23),lineWidth:needed ? 1.6:0.7))
            .shadow(color:accent.opacity(needed ? 0.4:0.18),radius:5,y:3)
            .rotation3DEffect(.degrees(4),axis:(x:1,y:0,z:0),perspective:0.52)
    }
}

struct BindCard: View {
    @EnvironmentObject var app: Cinema
    @State private var drive: Drive?
    @State private var clientID = ""
    @State private var secret = ""
    @State private var address = ""
    @State private var challenge: String?
    @State private var appLink: URL?
    @StateObject private var authorization = OfficialAuthorization()
    @State private var message = ""
    @State private var pending = false
    @State private var operation: Task<Void,Never>?
    @State private var path: [DriveNode] = []
    @State private var items: [DriveNode] = []
    @State private var loaded = false

    var body: some View {
        ZStack(alignment:.bottom) {
            Color.black.opacity(0.5).ignoresSafeArea().onTapGesture { close() }
            ZStack {
                if let drive {
                    VStack(spacing:14) {
                        HStack {
                            Text(drive.name).font(Ink.section)
                            Spacer()
                            Button("返回") { flip(nil) }.padding(10).bubble().accessibilityIdentifier("bindBack")
                        }
                        ScrollView {
                            VStack(spacing:14) {
                                if app.drives.contains(drive) { folders(drive) }
                                else { credentials(drive) }
                                if !message.isEmpty { Text(message).font(.callout).foregroundStyle(Ink.gold) }
                                if pending {
                                    HStack {
                                        ProgressView()
                                        Button("取消") { stop() }.padding(12).bubble()
                                    }
                                }
                            }.frame(maxWidth:.infinity).padding(.bottom,16)
                        }.scrollDismissesKeyboard(.interactively)
                    }.padding(20).frame(maxHeight:570).pane(32,heavy:true).iridescent(32)
                        .transition(CardTurn.from(-90))
                } else {
                    front.padding(16).frame(maxHeight:690).pane(32,heavy:true).iridescent(32)
                        .transition(CardTurn.from(90))
                }
            }.padding(12).transition(.move(edge:.bottom)).accessibilityAddTraits(.isModal)
        }.keyboardHost().onAppear {
            if let initial = app.initialDrive { app.initialDrive = nil; flip(initial) }
        }.onDisappear { stop() }
    }

    private var front: some View {
        let shelf = app.driveShelf
        return VStack(alignment:.leading,spacing:12) {
            HStack {
                Text("个人网盘").font(.system(size:25,weight:.bold))
                Text("11").font(.caption.bold()).foregroundStyle(Ink.cyan).padding(6).bubble()
                Spacer()
                Button { close() } label: { Image(systemName:"xmark").iconButton(38) }
                    .accessibilityLabel("暂不绑定").accessibilityIdentifier("bindClose")
            }
            Text("凭证仅存本机钥匙串 · 只读访问个人文件").font(.caption).foregroundStyle(Ink.secondary)
            ScrollView {
                // Eager grid keeps all 11 cards in the accessibility tree.
                Grid(horizontalSpacing:10,verticalSpacing:10) {
                    ForEach(0..<((shelf.ordered.count+1)/2),id:\.self) { row in
                        GridRow {
                            ForEach(0..<2,id:\.self) { col in
                                let index = 2*row+col
                                if index < shelf.ordered.count {
                                    let item = shelf.ordered[index]
                                    Button { flip(item) } label: {
                                        PassFace(drive:item,active:app.drives.contains(item),needed:shelf.required.contains(item))
                                    }.accessibilityLabel(item.name).accessibilityIdentifier("drive"+String(index))
                                } else { Color.clear.gridCellUnsizedAxes([.horizontal,.vertical]) }
                            }
                        }
                    }
                }.padding(.vertical,4)
            }.scrollDismissesKeyboard(.interactively).scrollIndicators(.visible)
        }
    }

    @ViewBuilder private func credentials(_ drive: Drive) -> some View {
        if let challenge {
            if let appLink {
                if let code = qr(appLink.absoluteString) {
                    Image(uiImage:code).interpolation(.none).resizable().frame(width:210,height:210)
                        .padding().background(.white).continuous(16).privacySensitive()
                }
                if challenge != appLink.absoluteString {
                    Text("设备码  "+challenge).font(.headline.monospaced()).privacySensitive()
                }
                Button {
                    if !authorization.show(appLink,drive:drive) { message = "无法打开官方授权页，请扫码" }
                } label: { Text("打开官方授权页").cta() }
            } else if let code = qr(challenge) {
                Image(uiImage:code).interpolation(.none).resizable().frame(width:210,height:210)
                    .padding().background(.white).continuous(16).privacySensitive()
            }
            Text("请在官方应用或授权页确认 · 等待授权结果").font(.caption)
        } else {
            VStack(alignment:.leading,spacing:12) {
                if drive.accessMode == .qr {
                    Text("官方二维码扫码登录，无需填写开发者 Client ID / Secret。").font(.caption).foregroundStyle(Ink.secondary)
                } else if drive == .openlist {
                    TextField("https:// 或局域网 http:// OpenList 地址",text:$address).keyboardType(.URL)
                        .padding(12).pane(14).accessibilityIdentifier("openListAddress")
                    TextField("账号",text:$clientID).padding(12).pane(14)
                    SecureField("密码或 Token",text:$secret).padding(12).pane(14)
                    Text("支持 HTTPS 与局域网 HTTP。密码仅用于本次登录。").font(.caption).foregroundStyle(Ink.secondary)
                } else if drive == .pan115 {
                    TextField("115 AppID · 需官方获批",text:$clientID).keyboardType(.numberPad)
                        .padding(12).pane(14).accessibilityIdentifier("client115")
                    Text("仅填写自己获批的官方应用配置。").font(.caption).foregroundStyle(Ink.secondary)
                } else {
                    TextField(drive == .baidu ? "AppKey":"Client ID",text:$clientID).padding(12).pane(14)
                    SecureField(drive == .baidu ? "SecretKey":"Client Secret",text:$secret).padding(12).pane(14)
                    Text("仅填写自己获批的官方应用配置。").font(.caption).foregroundStyle(Ink.secondary)
                }
                Button { login(drive) } label: {
                    Text(drive.accessMode == .qr ? "获取官方二维码" :
                         (drive.accessMode == .device ? "获取官方授权":"验证并绑定")).cta()
                }.accessibilityIdentifier("startDriveLogin")
            }.autocorrectionDisabled().textInputAutocapitalization(.never).disabled(pending)
        }
    }

    @ViewBuilder private func folders(_ drive: Drive) -> some View {
        Label("已授权 · 个人文件",systemImage:"checkmark.seal.fill").foregroundStyle(Ink.green)
        if drive == .pan115 && Pan115Provider().bound {
            Text("原有 115 连接仍可用。请从「添加来源 → 本地 / 个人网盘」导入根目录。").font(.callout)
        } else {
            if loaded {
                HStack {
                    if !path.isEmpty {
                        Button { browse(drive,Array(path.dropLast())) } label: { Image(systemName:"chevron.left").iconButton(38) }
                    }
                    Text(path.last?.name ?? "根目录").lineLimit(1)
                    Spacer()
                    Text("\(items.filter { !$0.folder }.count) 部").font(.caption)
                }
                Button { add(drive) } label: { Text("将当前目录影片加入片库").cta() }
                    .disabled(pending || !items.contains { !$0.folder })
                LazyVStack(alignment:.leading,spacing:10) {
                    ForEach(items) { node in
                        Button { browse(drive,path+[node]) } label: {
                            Label(node.name,systemImage:node.folder ? "folder.fill":"film")
                                .lineLimit(2).frame(maxWidth:.infinity,alignment:.leading).padding(10).pane(14)
                        }.disabled(!node.folder || pending)
                    }
                }
            } else if !pending {
                Button { browse(drive,[]) } label: { Text("浏览个人目录").cta() }
            }
        }
        Button("解绑并移除本机目录",role:.destructive) {
            stop()
            operation = Task {
                do { try await app.unbind(drive); close() }
                catch { message = "解绑未完成，请检查钥匙串权限" }
            }
        }.padding(12).bubble().disabled(pending)
    }
    private func qr(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let ci = filter.outputImage, let cg = CIContext().createCGImage(ci,from:ci.extent) else { return nil }
        return UIImage(cgImage:cg)
    }
    private func stop() {
        CinemaKeyboard.dismiss()
        operation?.cancel()
        operation = nil
        authorization.close()
        pending = false
        challenge = nil
        appLink = nil
        message = ""
    }
    private func flip(_ next: Drive?) {
        stop()
        Motion.liquidMorph.fire()
        path = []; items = []; loaded = false
        clientID = next == .pan115 ? Pan115Provider.appID:""
        address = ""; secret = ""
        withAnimation(Motion.liquid) { drive = next }
        if let next, next.accessMode == .qr { login(next) }
    }
    private func close() {
        stop()
        app.pending = nil
        app.initialDrive = nil
        withAnimation(Motion.stage) { app.binding = false; app.drives = Drives.bound }
    }
    private func login(_ drive: Drive) {
        stop()
        let attempt: KitBridge
        do { attempt = try KitBridge.draft(drive,id:clientID,secret:secret,address:address) }
        catch {
            message = drive.accessMode == .qr ? "扫码登录初始化失败，请重试" :
                "请核对官方应用配置或 HTTPS / 局域网 HTTP 网关地址和账号"
            return
        }
        pending = true
        operation = Task {
            defer {
                if !Task.isCancelled {
                    pending = false; challenge = nil; appLink = nil
                    authorization.close()
                }
            }
            for await state in attempt.login() {
                guard !Task.isCancelled else { return }
                switch state {
                case .unavailable(let reason): message = reason; return
                case .code(let text,let url): challenge = text; appLink = url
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
                            message = "请选择目录导入个人影片"
                        }
                    } catch { message = "授权未保存，请重试" }
                    return
                }
            }
            if !Task.isCancelled { message = "授权未完成，请重新获取" }
        }
    }
    private func browse(_ drive: Drive,_ next: [DriveNode]) {
        stop()
        pending = true
        operation = Task {
            defer { if !Task.isCancelled { pending = false } }
            do {
                let client = try AccountStore.device.session(drive)
                let rows = try await client.directory(next.last?.id)
                try Task.checkCancellation()
                path = next; items = rows; loaded = true
            } catch {
                if !Task.isCancelled {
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
        operation = Task {
            defer { if !Task.isCancelled { pending = false } }
            do {
                try await app.add(c)
                close()
            } catch {
                if !Task.isCancelled {
                    app.drives = Drives.bound
                    message = "导入失败，请检查目录、文件与访问权限"
                }
            }
        }
    }
}
