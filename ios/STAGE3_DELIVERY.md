# Prism 4K · Stage 3 本机验收

工作根 F:\4k。变更限 ios/。没有更改共享工作区其他目录、提交、推送或触发工作流，没有用账号做登录、写入或删除实验。

## 本机可复核结果

Windows x64 Swift 6.1.2 (swift-6.1.2-RELEASE)。从仓库根：

```powershell
powershell -NoProfile -ExecutionPolicy RemoteSigned -File ios/Test-Windows.ps1
ios/.local/actionlint.exe .github/workflows/ios-build.yml
python -B -c "import plistlib,yaml,pathlib; print([list(yaml.safe_load(pathlib.Path(n).read_text(encoding='utf8'))) for n in ('ios/project.yml','.github/workflows/ios-build.yml')]); print(plistlib.load(open('ios/Info.plist','rb'))['NSAppTransportSecurity'])"
```

- 续跑中断处现有 XCTestRunner：PrismTests 9、Stage3Tests 10，19/19。补测后重新编译并链接 XCTestRunner：**PrismTests 9、Stage3Tests 12、DriveTests 6，27/27，0 failures (0 unexpected)**。最后一轮原始输出在本机忽略目录 ios/.local/XCTestStage3.txt，不是仓库依赖。测试驱动直接调用 swiftc 及 XCTest，不等价于 Apple Host。
- swift-frontend -parse 检查应用与测试共 24 个 Swift 文件；Package.swift 用 swiftc -typecheck -package-description-version 5.9.0 和工具链 ManifestAPI 通过。项目、工作流两份 YAML 用 PyYAML 通过；plistlib 通过，未打开任意明文 ATS；Git Bash -n 3 个 run 块通过；actionlint 1.7.12 退出 0。工作流本身未改。
- 用已有 Libmpv iOS arm64 的 client.h、stream_cb.h 检查 Decoder、Stream 和字幕命令相关 Swift/C 绑定，成功（Windows CRT 的 strdup 弃用警告 1 条）。在临时副本以类型替身代替 Vault/SHA256、去掉 UIKit 授权窗，单独检查 provider 与 115 会话类型成功；这一步不验证 Keychain、加密或窗口。
- 本机真实回环 HTTP 联调：将 backend/app 的两个现有 FastAPI 路由挂在随机 127.0.0.1 端口，DB 仅在 ios/.local 临时目录初始化。Swift 客户端经独立探针调用 health → POST → MediaInput.open 单字节探测 → Range 100-163（206、64 字节、总长 262144）→ DELETE，MockMagnetEngine 创建/释放各 1 次。GET subtitles/search 返回 5 个 prism4k_demo，全部下载验证：ASS 1815/1287、SRT 618/392/390 字节。该次不是 URLProtocol，但引擎和字幕内容是内置样本，未发 BT 流量、未连真实外站字幕服务。探针保留于本机 ios/.local/check.swift 和 check.py，不随源码分发。

## 实现与契约差异

- Core/Transport.swift、Player/Stream.swift：临时 URLSession 无 Cookie 缓存和凭据存储，禁隐式跳转；手工重建 Range + identity、仅跟 302/307 最多 5 跳，防循环、拒降级。跨源（含端口变化）永久去除敏感头，只保留 UA 和无参数官方根 Referer。HTTP 限显式配置、同源的本机/局域网桥且不带凭据。206、Content-Length、Content-Range、实际字节数、分块间总长均校验，不接受无长度分块响应。每个游标最多当前 2 MiB 加下一块；seek、取消和关闭废弃旧代结果，阻塞读可被唤醒。
- Player/MagnetBridge.swift、Playback.swift、Prism4KApp.swift、UI/Private.swift：GET magnet/health，POST magnet/sessions 的 magnet_uri、file_hint、preferred_index:null，基于服务根和返回会话 ID 重建流 URL，精确校验路径；失败、切源、取消、结束、退播都汇合到单会话 DELETE。取消时等待已发 POST 返回 ID 后释放；若 POST 响应丢失或 DELETE 网络失败，无法保证远端回收。后端测试引擎的 engine 实为 torrserver、hint 含“模拟”，客户端识别为测试。后端 URI 解析接受长度 ≥20 的 BTIH/BTMH，客户端严格限定单 BTIH（40 hex 或 32 base32）；resolve 的磁力项可能无 file_hint，传空串。收到 503 不假装就绪。
- 直连 TorrServer 不是中控接口：使用[上游 stream API](https://github.com/YouROK/TorrServer/blob/master/server/web/api/stream.go) 的 stat、file_stats、index、play，不持久化、不按共享 hash 删除；关闭本地 reader，远端按其自身策略回收。直连仅发送 BTIH，依赖服务端寻源；不传 tracker、凭据，失败不静默转投其他服务。当前 backend 的 TorrServerEngine 使用另一种路径 /stream/{hash}/{index}，两者不是同一协议，均需与目标 TorrServer 版本实测。
- Player/Subtitles.swift、Panels.swift、Decoder.swift：字幕卡按需 GET subtitles/search，电影空季集、剧集传 season/episode，languages=zh,en；下载限定白名单 ID 和相对路径、UTF-8、ASS/SRT 正文与类型、2 MiB 上限，UUID 临时文件不使用远端文件名，关闭解码器移除。后端 text/x-ssa 和 application/x-subrip 已联调。按 [mpv sub-add](https://mpv.io/manual/stable/#command-interface-sub-add) 传三个独立参数，测试校验命令数组，不代表画面已验证。私库禁止云查询。
- Player/PlayerScreen.swift、Telemetry.swift：三栏等宽侧翼、中央规格胶囊，仪表盘以 GeometryReader 安全区域内宽高计算并允许短屏滚动，无旧固定尾边距和坐标。Core/Contract.swift、Policy.swift 补齐本机端点、上报测试入口、视频选择和 LRU。project.yml 更新 0.3.0，Package.swift 纳入跨平台实现，新增 Test-Windows.ps1、Prism4KTests/Stage3Tests.swift、DriveTests.swift，README 更新验收入口。

## 四盘：能力与边界

CloudDrive/Share.swift、Providers.swift 的真实本地代码负责按域和路径解析四家分享标识与提取码，遍历有界分页和目录、选视频、处理已授权 SDK 结果和账本。**本地解析不等于查到存活或已转存。** 未签约能力默认不可用，不能将未经授权的网页端点当开放 API。测试专用 AuthorizedDrive 通过 URLProtocol 在 .invalid 回放领域事件，并非四家生产 HTTP 协议。

| 网盘 | 现场具备 | 仍缺 |
| --- | --- | --- |
| 夸克 | pan.quark.cn/s/ 分享标识解析、选择和账本状态机测试 | [官方 Skill](https://www.quark.cn/documents/help/quark-drive-skill) 不等于本 iOS 客户端获得授权。缺官方移动授权、分享列表与接收、建目录、原画和条件删除权限；未复用 drive-pc 会话。 |
| 移动 | caiyun.139.com/m/i?、yun.139.com 等标识解析和领域回放 | [合作入口](https://yun.139.com/doc/contract.html) 不是已获批的个人云 SDK；缺扫码、网页回调、续期、分享、转存、原画和条件清理。 |
| 天翼 | cloud.189.cn/t/ 与 web/share?code= 的解析和领域回放 | [能力开放](https://cloud.189.cn/web/open) 未提供本应用的合作资质和授权配置；不将开放平台账号登录等同于个人盘读写权限，未接扫码、网页回调、列表、转存、原画和清理。 |
| 115 | Pan115.swift、Pan115Wire.swift：运行时 AppID 和凭据入本机非同步 Keychain，获批后按官方设备码 SHA-256 PKCE、状态轮询、换票与串行刷新、个人目录与 folder/add、个人 pick_code 的 ufile/downurl 协议；URLProtocol 测试成功。 | [官方 API 索引](https://open.115.com/doc/search-index.json) 未列所需的第三方分享接收及归属原子条件删除。仅在官方下发 HTTPS 115 域挑战链接时才可用 [ASWebAuthenticationSession](https://developer.apple.com/documentation/authenticationservices/aswebauthenticationsession) 便捷入口，最终仍由扫码状态和 PKCE 确认；[独立授权码换票](https://github.com/truewhile/MeBox/blob/main/115doc/115开放平台/接入指南/接入授权/授权码模式/用授权码换取access_token.md) 要求 secret 和注册回调域，未伪装为免扫码登录。未实盘。 |

对照 collectors/drive_protocols：其 115 POST ufile/files 明注为回放模拟，不是正式接收接口，Swift 不调用；个人列表/建目录/downurl 方法和 Bearer 方式对应，UA 版本升至 0.3。其余三家参考端点不等于获批 SDK。Python 某些分支将错误提取码、空直链、无视频或文件变更归入 share_dead；iOS 仅已授权列表明确过期或撤销时上报并继续下一候选，其他失败不污染中控。只有明确接收失败且配额不足才从最旧的未占用项开始清到目标字节上限附近，并以同 nonce 最多重试一次。删除要求本机账本、盘/账号/目录/文件/nonce/版本与远端回执一致且具备原子条件删除；没有清空全盘回收站的方法。

**仍待实测**：获批应用凭据和合作 SDK、iOS Keychain 和系统授权回调、真 TorrServer/libtorrent、自有 4K 播放拖动及切源、ASS 渲染/滑条、5.4–6.9 英寸横屏、Mac Xcode 16.4 编译链接与模拟器、真机、归档和 IPA。未运行任何真实网盘写删试验。
