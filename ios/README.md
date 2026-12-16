# Prism 4K · iPhone Stage 3

项目位于 `F:\4k\ios`。iOS 17+，SwiftUI + UIKit。**不是现成的已签名安装包。** 应用工程由 XcodeGen 生成；本目录的 Package.swift 仅供无 iOS SDK 时独立测试 Swift 契约、传输、缓存和协议状态机，不是替代应用的播放器。

## Windows 验证

在工作根运行 `powershell -NoProfile -ExecutionPolicy RemoteSigned -File ios/Test-Windows.ps1`。要求 x64 Swift 6.1.2、XCTest、Windows SDK、VC CRT 和模块映射；可用配置好的开发终端，或当前机器已经准备好的 ios/.local 隔离环境。此环境不随源码分发。详见 [Stage 3 验收记录](STAGE3_DELIVERY.md)。

## Mac 构建、验证与交付

在仓库根执行（Xcode 16.4，已安装 iOS 18 模拟器）：

```sh
cd ios
export DEVELOPER_DIR=/Applications/Xcode_16.4.app/Contents/Developer
brew list xcodegen >/dev/null 2>&1 || brew install xcodegen
swift test
xcodegen generate
xcodebuild -resolvePackageDependencies -project Prism4K.xcodeproj -scheme Prism4K
xcodebuild test -project Prism4K.xcodeproj -scheme Prism4K -destination 'platform=iOS Simulator,name=iPhone 16,OS=latest'
xcodebuild archive -project Prism4K.xcodeproj -scheme Prism4K -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' -archivePath "$PWD/Prism4K.xcarchive" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO
mkdir Payload
ditto Prism4K.xcarchive/Products/Applications/Prism4K.app Payload/Prism4K.app
ditto -c -k --keepParent Payload Prism4K-unsigned.ipa
unzip -tq Prism4K-unsigned.ipa
```

请在干净的构建目录运行归档和打包步骤，避免混入已有 Payload。仓库的 `.github/workflows/ios-build.yml` 在 push 或 workflow_dispatch 使用 macos-15，选择 Xcode 16.4，按 UDID 自动选可用的 iOS 18 iPhone，跑 XCTest、归档，检查主二进制、arm64、着色器、plist、签名及 ZIP 结构。成功后在 Actions 对应运行的 Artifacts 获取 **Prism4K-unsigned**，解压外层下载包，内含 `Prism4K-unsigned.ipa`。普通 iPhone 不能直接安装；请在 Xcode 选自己的 Team 和唯一 Bundle ID、配置开发签名后 Run 或用合规的签名/描述文件重新签署应用与嵌入框架。未向远端推送、未触发工作流。

## 文件与运行路径

- `Prism4KApp.swift`：会话、历史、收藏、页面路由、横屏、退播生命周期。
- `Core/Contract.swift`：home、media、search、play/resolve、play/report 五个客户端接口；不调用 internal/ingest。按白名单编码播放请求（电影季集为 null），仅传 provider / is_vip，不包含凭据、标题、私库链接。适配服务端 results、similar、has_magnet_fallback。
- `Core/Policy.swift`：按服务端顺序过滤、去重、排除、绑定网盘、规格底线与磁力置尾（至少 10 做种）；单调时钟连续停滞严格超过 2.5 秒才触发一次，暂停、拖拽、跳转或结束重置，耗尽不循环；持久化 LRU 归属票据、设计令牌。
- `UI/`：影院主场、搜索、详情、长按预览、来源面板、偏好和绑定。优先服务端氛围色，缺失时采样图像；海报按显示尺寸下采样，缺图显示题名。停服不伪造片单/探针。
- `Library/PrivateLibrary.swift`：私库独立于播放中控；仅在设备上用 Keychain 保存连接和安全作用域书签。Emby/Jellyfin 读取 Movies/Episodes，Plex 枚举分区，SMB、WebDAV、文件夹、115 列出选中目录的直接子文件，不递归整盘扫描。WebDAV 需要 Basic 或匿名访问；原片直读要求 HTTPS、精确 Range 206 和 Content-Range/Content-Length，支持受控 302/307，不豁免自签名 TLS。SMB 通过 AMSMB2 的共享和分块接口。文件提供商可能需自行下载 iCloud 原片后才能访问。
- `Player/Stream.swift`：HTTP 和 SMB 进入 libmpv 的只读自定义协议，URLSession 临时会话、2 MiB 分块、可取消随机访问，不将授权头交给命令行或写入日志。`Decoder.swift` 使用 Libmpv C API，gpu-next → Vulkan/MoltenVK → CAMetalLayer、VideoToolbox、软件回退、ASS、解码线程和 128 MiB/60 秒上限的解复用预缓冲。缩略图为独立静音解码器 keyframe + screenshot-raw，不拖主播放头。`Playback.swift` 维护以当前时间重开备用源、实测码率/缓存/轨道/章节、按内容帧率申请刷新范围；Plex 同一条目多份 4K Media 可走真实本机备用队列，分段 Part 不当作同片备源。切换重开解码器，不承诺零黑帧。
- `Player/PlayerScreen.swift`、`Telemetry.swift`、`Panels.swift`：横屏 HUD、手势、仪表盘、磁吸进度、浮卡、片头片尾。码率是 mpv 的音视频包级属性之和，不是网络吞吐测速。人声使用 FFmpeg EQ/音量与兼容解码器的 AC-3 DRC，并非全格式人声分离；空间开关请求系统多声道。锐化、deband、外部 Anime4K CNN x2 S 走 gpu-next 着色器，不在无需放大时承诺超分。AirPlay 使用系统路由选择器，不实现独立视频投送协议。
- `CloudDrive/Providers.swift`、`Pan115.swift`：网盘插件、Keychain、缓存账本、115 PKCE 与续期。四个适配器都遵循 CloudDriveProvider。未签约的 SDK 必须返回未接通，不能填写自造地址或改用第三方扫码中转。
- `Prism4KTests/PrismTests.swift`：契约/隐私、可见性、选源、卡顿与耗尽、LRU、设计常量。

## 基础回归操作

1. 在 Mac 启动已有的 Stage 1 演示服务（模拟器默认 `http://127.0.0.1:8000/api/v1`）。真机在「我的 → 影片服务」填设备可达、受信任的 HTTPS 根地址或开发机的 `http://主机名.local:8000/api/v1`。主机名需能解析且服务端生成的图片 URL 必须可达。私库地址要求 HTTPS 或 smb://，不能把 NAS Token 填入影片服务地址。
2. 「臻映」观察 64% 巨幕、Aura、滚动沉降和双胶囊；长按海报 0.28 秒 → 预览 → 收藏 → 查看详情 → 参数、选季、选集。搜索「沙丘」并对照本地来源。免费池没有启用且可用的磁力候选、也未绑盘时点播放，从底部出现 3D 翻转面板；演示分享链接仅供契约/UI，不能用于验证实际全片。
3. 无服务也能验收播放器：「片库 → 添加来源 → 本地 / 个人网盘 → 从文件选片」，选择有权使用的本地 MKV/MP4，点海报 → 立即播放。或连接 Emby 根路径（含所需 /emby）、Jellyfin 根地址、Plex 服务根地址并填只读 API Token；SMB 填 `smb://主机/共享名/视频目录`。私库免验片，不上报中控。
4. 横屏查看顶部码率图（播放一段时间后采样）、拖过章节、长按 0.3 秒左右微滑、两侧上下滑、双指缩放、字幕偏移、声场、滤镜。用自有 Plex 同条目的两份完整 4K 版本，在测试环境让首份停止供数，等缓冲耗尽观察 >2.5 秒后的保进度切换；再对照暂停、拖动、耗尽。剧集抽屉、片头与下集依赖包含集信息及时间区间的可播条目，当前免费池转存未接通，尚需端到端验证。
5. 退播检查「继续观看」和「我的」。无可核验的缓存回执时清理计数应保持 0；该指标仅指应用账本，不是网盘总占用。

## 外部条件与边界

- 「我的」可录入或更换获批的 115 AppID，更换后需重新授权。各家权限、协议和现场验证情况见 [Stage 3 验收记录](STAGE3_DELIVERY.md)。请勿把个人文件授权或 URLProtocol 夹具当作分享接收已接通。
- 「我的 → 磁力流式兜底」可保存可信局域网 TorrServer 根地址；留空使用影片服务。没有网盘时，服务端标有磁力备源的影片可直接进入选源。仅对自有/获许可内容使用；远程影片服务须 HTTPS。
- 「字幕 → 云端双语」按需搜索，演示数据按来源显示；选择后加载至当前播放器，可调字号、位置和延迟。私库不向中控发片名。AI 补译和应用更新未接通。
- 缓存名 `/.Prism4K_AutoCache`。0.3 秒是秒传的计时目标而非超时强杀或成绩。缓存只接受创建时返回的设备 nonce、账号、父目录、文件 ID 和版本一致的回执；播放中的项锁定；删除前重核，SDK 必须支持原子版本条件删除及仅指定条目的回收站清理，否则拒绝。无全盘清空接口。只在确认移除后累计字节。本轮没有真实账户写删测试。
- 码流支持取决于封装、芯片、MPVKit 补丁、EDR 屏幕和音频路由。配置动态峰值检测与色调映射不能证明 DV P5、P7（尤其 FEL 双层）、P8 元数据逐场景完整保真，TrueHD/EAC3 解码也不等于 Atmos 对象音频直通。MKV、HEVC 10bit、AV1、ASS、色彩、HDR、空间声、120 Hz、功耗、切源耗时及实际出包均需 Mac/真机素材矩阵。当前 Windows 没有 Xcode/iOS SDK 或真机。

## Stage 2 历史基线与依赖核对（Stage 3 结果见验收记录）

- 在 Windows 以隔离的 Swift 6.1.2 工具链把 Core 直接编为可测试模块，再链接未改动的 PrismTests.swift 与本机 XCTest 入口。9 例、0 失败；全应用 Swift 文件执行 swift-frontend -parse；SwiftPM manifest 单独 typecheck。Libmpv 1.1.1 的 iOS XCFramework 校验 SHA-256 后以真实 C 头做解码器和回调类型检查；部分非 Windows 能力用临时类型替身，仅作子集检查，不是 iOS 编译。
- 通过只读 SQLite 快照复制到内存，运行本仓库 backend 的服务函数，分享内容脱敏后由 Swift 解码：5 个巨幕、6 个栏目、16 份详情、32 集、1 条搜索命中、5 个队列候选；反馈仅写内存副本。没有更改 backend 或访问真实网盘。
- PyYAML 解析 project.yml / ios-build.yml，plistlib 解析 Info.plist，Git Bash -n 检查工作流脚本，actionlint 1.7.12 检查工作流。Mac CI、SPM 全部二进制链接、XCTest iOS Host、模拟器布局、真机与 IPA 未在本机运行。
- 依据：[MPVKit 1.1.1 清单](https://github.com/mpvkit/MPVKit/blob/1.1.1/Package.swift) / [Metal 示例与补丁说明](https://github.com/mpvkit/MPVKit/tree/1.1.1) / [mpv 手册](https://mpv.io/manual/stable/) / [AMSMB2 3.4.0](https://github.com/amosavian/AMSMB2/tree/3.4.0) / [Anime4K 上游着色器](https://github.com/bloc97/Anime4K/blob/7684e9586f8dcc738af08a1cdceb024cc184f426/glsl/Upscale/Anime4K_Upscale_CNN_x2_S.glsl)（已保留 MIT 声明）。发布前应复核静态链接、再链接及许可证分发义务。
- [Emby 原画直读](https://dev.emby.media/doc/restapi/Video-Streaming.html) / [Plex PMS](https://developer.plex.tv/pms/) / [Jellyfin OpenAPI](https://api.jellyfin.org/) / [115 官方接口索引](https://open.115.com/doc/search-index.json)（参数对照[离线文档镜像](https://github.com/truewhile/MeBox/tree/main/115doc)）/ [移动合作入口](https://yun.139.com/doc/contract.html) / [天翼开放平台](https://cloud.189.cn/open/web_main/index_open.html) / [夸克官方站](https://pan.quark.cn/) / [Apple 设备专用 Keychain](https://developer.apple.com/documentation/security/ksecattraccessiblewhenunlockedthisdeviceonly) / [macOS 15 runner 清单](https://github.com/actions/runner-images/blob/main/images/macos/macos-15-arm64-Readme.md)。
