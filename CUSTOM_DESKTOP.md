# FlClash 0.8.94 · othercat 桌面定制版

基于官方 `v0.8.94`（`7e7f1f89f363c31bbb7aa5af3f34a8b5c32a7a19`）。
macOS、Windows 和 Android 共用 [pubspec.yaml](pubspec.yaml) 的版本与构建号。
下文包含 Windows x64 便携版的本地打包说明。
目标为 Apple Silicon macOS，以及 Windows 10/11 x64。
本次 Apple Silicon 包使用 Xcode 27.3 构建，最低系统为 macOS 12。Windows ARM64 不在本次构建范围内。

### 微信直连遇到 IPv6 无路由

定制核心的 `type: direct` 出站支持可选的 `fail-fast-ipv6-no-route: true`。
把它设在微信专用出站，配合 `ip-version: ipv4-prefer` 使用。核心先尝试可用地址。
当此次直连的所有拨号都收到系统的 IPv6 主机或网络不可达错误时，立即将失败返回给客户端。
普通超时和混合地址错误沿用原有重试策略。UDP 套接字初始化识别相同错误，UDP 数据报仍按原有方式发送。

设备通过热点或旁路由使用新版网关时，规则可以按微信专用域名匹配。缺少域名和进程名的连接可按已核实的单个 IPv6 地址和端口匹配。遇到新的匿名目标时需要补充证据。
在设备上独立运行代理时，此选项需要包含该功能的核心。iPhone、iPad 可直接使用新版 Mac 提供的网关。

本版保留从配置到内核的字段传递修复：`tun.auto-detect-interface: false` 在读取、
重新载入后仍为 `false`。同时兼容旧内核 JSON 中的 `AutoDetectInterface` 名称。
配置未指定该字段时沿用上游内核默认值 `true`。修复适用于标准配置和脚本覆写后的配置。

显式提供 `tun.stack` 时同样保留 YAML 值；未提供时沿用应用界面的选择。
这允许配置携带 `stack: gvisor`，避免在原生载入时被桌面默认的 mixed 覆盖。
本机 Syncthing 实测：mixed 下认证公告请求超时，关闭 TUN 或改为 gVisor 后恢复；
IPv6 没有上游路由的情况另行记录，不以一次 IPv4 成功推断所有网络环境。

同时修复全量 TUN 与其他 VPN 的出口选择：开启自动识别时，先查询目标地址的系统路由，
识别系统动态下发的 VPN 路由；发现出口仍为本应用 TUN 时，继续使用上游的物理出口
回退和防回环检查。macOS 使用原生路由套接字，Windows 使用 `GetBestInterfaceEx`。
该出口识别修复位于桌面桥接层，无需固定网卡名，也不替换显式指定的节点出口网卡。

全量 TUN 应保留 `tun.auto-detect-interface: true`，配合 `route-exclude-address`、
DNS 和 DIRECT 规则提供 VPN 兼容。`false` 仍按 YAML 生效，但它关闭了自动绑定出口；
同时开启 `auto-route` 时需要另行提供有效出口或路由，否则可能发生回环断网。
第一版仅修复了字段传递，不能据此推断该组合可用于全量 TUN。

该选项控制内核是否自动绑定出口网卡。需要和实际 VPN、DNS、路由及代理规则一起配置；
客户端不会把某一家 VPN 或公司域名硬编码进产品。用户的节点、订阅和私人 YAML 不随发行物提供。

CI 桌面构建附带 `BUILD-INFO.json` 和 `SHA256SUMS`，可核对源码提交、平台和文件摘要。
产物名称中的 `othercat-yaml4` 用于区分官方版及此前版本。使用官方在线更新会替换本定制修复。

同一份 YAML 可以把旧版 Clash 能读取的节点、分组和 DNS 策略写在标准字段，
把额外桌面配置写在顶层 `x-flclash-desktop`。定制版在 macOS/Windows 的原生
校验及读取入口展开该字段，再交给上游配置解析器；没有扩展段的配置保持原有行为。
其他客户端只读取标准字段。旧版 Clash 不支持的节点类型不能直接放进标准 `proxies`。

扩展格式如下，示例使用虚构节点：

```yaml
proxies:
  - {name: shared, type: ss, server: example.com, port: 443, cipher: aes-128-gcm, password: example}
proxy-groups:
  - {name: choose, type: select, proxies: [shared]}
rules:
  - DOMAIN-SUFFIX,example.org,choose
  - MATCH,DIRECT
dns:
  nameserver-policy:
    '+.example.com': https://dns.example/dns-query
x-flclash-desktop:
  proxies: # 追加桌面节点；名称不得与公共节点重复
    - {name: desktop, type: vless, server: example.net, port: 443, uuid: 00000000-0000-0000-0000-000000000000}
  proxy-order: [desktop, shared] # 可选，必须恰好覆盖全部合并后的节点
  proxy-groups: # 可选，整体替换公共分组，以保留桌面的成员、顺序及默认选择
    - {name: choose, type: select, proxies: [desktop, shared]}
  rules-before:
    'DOMAIN-SUFFIX,example.org,choose':
      - PROCESS-NAME,example.exe,DIRECT
  dns:
    nameserver-policy: # 按域名覆盖公共策略，保留其他 DNS 设置
      '+.example.com': [https://dns.example/dns-query, system]
```

从构建 2027010201 开始，`rules-before` 使用完整的公共规则作键，在它前面依次插入
`PROCESS-NAME`、`PROCESS-PATH` 或 `AND` 规则。该公共规则必须恰好出现一次。
修改它时同步更新对应的键。缺失和重名会使导入失败，避免例外规则改变优先级。

桌面扩展还可追加不重名的 `proxy-providers`，设置仅限回环的 `dns.listen`、
`tun.stack`、`tun.route-exclude-address` 和私有 `secret`。启用 TUN、控制接口和局域网
代理仍由本机开关决定。Windows 和 macOS 的 HTTP 提供方缓存路径由客户端按配置生成。
Android 和 Linux 读公共段。手机按系统授权启用 VPN。[9RT 构建和升级](android/9RT.md)
沿用原签名和包名。旧定制桌面版本会拒绝未知扩展字段，升级前保留旧 YAML。

Shadowrocket 通过“配置”页从文件导入公共段，检查能否编译、查看策略组和规则，
再验证实际分流。仅在首页看到节点不能证明分流和 DNS 已生效。整份文件包含私有内容，
忽略扩展的客户端也能读到文件中的原文。
私有配置仅在本机验证，不上传到转换服务或源码仓库。

开发验证：

```sh
flutter pub get
flutter analyze --no-fatal-infos
flutter test --reporter expanded
(cd core && CGO_ENABLED=0 go test -v . ./routeiface ./profilecompat)
dart setup.dart macos --env stable
# Windows 主机：dart setup.dart windows --env stable --targets zip
```

发行工具链沿用上游 CI 的 Flutter `3.44.4`、Go `1.26.4`。
macOS 使用 Xcode `26.3` 构建，运行系统下限由上游平台配置决定。
Windows CI 优先使用 Visual Studio 2026。构建成功与真实 VPN/Windows 10 实机验收分别记录在
[Issue #1](https://github.com/othercat/FlClash/issues/1)；未执行的验证不代表通过。

Windows 使用完整的免安装 ZIP。解压到固定目录后运行其中的 `FlClash.exe`，
保持同目录的 DLL、内核和 TUN 服务组件完整；首次开启 TUN 时按应用提示完成系统授权。

此前未完成的调查与脚本保存在
[`archive/20261114-unfinished-customization`](https://github.com/othercat/FlClash/tree/archive/20261114-unfinished-customization)。

## Fishport 桌面便携包

含 Fishport 的桌面版本在读取带有 `x-fishport-protocol: phantom` 的 SOCKS5 节点时，
由 FlClash 启动同包的普通用户进程 `FPPhantomCore`。在共享 YAML 中使用稳定的订阅节点 ID，
或官方订阅显示名中第一个竖线前的唯一名称。客户端在内存中为这些节点填写本次的回环端口、
证书指纹及随机口令，手动选择和 URL 测速使用同一套节点。官方库负责 Phantom 的实际 TCP 连接。
每台设备只从当前登录用户的主目录读取 UTF-8 文件。macOS 使用 `~/fishport-pass.txt`，
Windows 使用 `%USERPROFILE%\fishport-pass.txt`。第一行填写账号，第二行填写密码。
缺文件、不能读取、格式错误或官方拒绝账号时，节点卡片显示具体提示。点按或悬停可查看路径和填写方式。
新增或更正文件后客户端自动重试，登录成功后恢复正常的节点测速显示。
助手的设备状态位于 FlClash 应用数据目录，退出客户端时助手随之退出。

从 Mac 构建 2026121801 起，Fishport 手动测速和自动健康检查共享一条独立队列。
同一节点、地址、预期状态和统一延迟设置下的重叠请求复用当次结果。每次只测一条
Phantom 线路，排队时间不计入延迟。节点卡片区分排队中、测速超时、线路切换失败、
上游连接失败及其他测速请求失败。队列最多容纳 64 个不同的请求，满时可稍后重试。
若启用统一延迟，首个 HEAD 有效但连接无法重用时保留首个结果。
测速超时只反映这次检查，不能单凭它判断其他网站能否访问。使用时需配套更新
桌面客户端、内核及同包的原生助手，无需在个人配置中添加内部标志。

解压后运行 `FlClash.app` 或 `FlClash.exe`，自行导入个人 YAML。
Mac 包使用本地 ad-hoc 签名。Windows 包携带 x64 微软运行库。两端均无需 Python 或开机服务。

打包机使用与当前 Flutter 客户端匹配的构建目录。Apple Silicon 上从 `services/phantom`
执行 `CGO_ENABLED=1 GOARCH=arm64 go build -trimpath -o FPPhantomCore .`；
Windows x64 助手可用 `GOOS=windows GOARCH=amd64 CGO_ENABLED=0 go build -trimpath -ldflags="-H=windowsgui" -o FPPhantomCore.exe .` 构建。
打包输入目录包含对应助手、Fishport 1.2.52 的官方平台库（`libnfxcore.dylib` 或
`nfxcore.dll`）、官方的 `rd.bin`、`rs.bin`、`api-transport-bundle.b64` 与
`airport-id`。Windows 输入还包含 [windowsCrt](tool/windows_portable.dart) 列出的 10 个
Microsoft VC++ x64 运行库。打包器还会在 `Fishport/` 下放置一份 `vcruntime140.dll`。

在构建 Mac 上执行 `dart tool/package_fishport.dart --help` 查看参数。
指定 `--platform`、`--app`、`--runtime` 和新的 `--out` ZIP 路径。
打包器检查应用和运行组件后生成 ZIP。

### 在 Mac 上一键生成 Windows x64 便携包

配置好打包机后，双击 `package_latest_windows.command`，从“下载”目录取走
`FlClash-Fishport-Windows-x64-构建号-提交短码.zip`。工具会核对已生成的同一构建，
摘要一致时直接复用。不同内容的同名文件会保留。

工具使用已登录的 GitHub CLI 读取 `othercat/FlClash` 的 `Custom desktop` 工作流，
按最近完成的推送或手动构建选择成功且未过期的 Windows x64 产物，包含修复分支。
GitHub 仅提供基础包。Fishport、VC++、助手和完整便携包均保留在本机。
解压后可用 `BUILD-INFO.json` 追溯提交和组件，用 `SHA256SUMS` 核对文件。

首次配置时，在仓库外准备同一数据卷上的本机工具目录，将其绝对路径设为
`PACK_DIR`。使用已核验的本地 `fishport-1.2.52-vc14-windows-x64.zip`，
内含平铺的 5 份厂商文件和 10 份 VC++ DLL。文件名和整包摘要固定在
[package_latest_windows.dart](tool/package_latest_windows.dart)。仓库不分发这些依赖。

```sh
# 在 FlClash 仓库根目录执行，PACK_DIR 中已放入上述本机资源包。
flutter pub get
dart compile exe -p .dart_tool/package_config.json tool/package_latest_windows.dart -o "${PACK_DIR:?}/pack-windows"
install -m 700 tool/package_latest_windows.command "$PACK_DIR/package_latest_windows.command"
ln -s "$(command -v go)" "$PACK_DIR/go"
```

可在“下载”目录创建该入口的符号链接。经校验的 `FPPhantomCore.exe` 可以和入口放在一起。
只有源码目录和程序摘要均匹配才复用它。否则工具读取构建提交中的 `services/phantom`，
校验源文件后用本机 Go 离线交叉编译。工作流产物结构或助手依赖不兼容时会报错。
打包不读取用户登录文件，也不会启动或更改正在使用的代理。

## 主开关、测速和 Mac 网络服务

从 2026121802 起，关闭主开关会停止本轮自动测速和排队中的后台请求。
此时仍可点击节点手动测速。打开时按已有选择启动检查，规则模式从配置中的第一个策略组
沿选中路径查找，全局模式从 GLOBAL 开始。可在通用代理里选择优先使用的节点或策略组。
其余按需测速的组随实际使用启动，显式配置 lazy: false 的组仍会主动检查。

所有普通节点共用四个测速名额，手动请求优先获得空闲名额。整组手动测速先合并同一批中
目标和测试 URL 都相同的请求。Fishport 继续单独串行测速。上限针对测速任务，
不限制正常业务连接。切换组不会强制改变其他选择，无需为这个版本修改 YAML。

Mac 自动设置 DNS 识别完整的网络服务名（例如 iPhone USB 2）。关闭时按原服务恢复
自动获取或原有手动列表。若服务的 DNS 已被其他程序或用户改动，保留最新设置。

### Mac 蜂窝上游保护

从 `2026121901` 起，主开关打开时按实际 IPv4 默认出口识别 iPhone、iPad USB、
明确标为移动宽带或 USB 共享的网卡，以及 macOS 标记为 `EXPENSIVE` 的 Wi-Fi。
不靠网卡编号、服务优先级、SSID 或固定 IP 判断。仅插入手机、开启 Wi-Fi 热点或连接雷雳
网桥不会触发保护。无法识别时沿用普通策略。TUN 接口变化会触发复核，另每 10 秒核对
原生路由，稳定且已识别的网络无需重复执行系统命令。在日志里搜索 `[Uplink]` 可确认切换。

- 经 mihomo 公网 TCP 拨号器的新连接最多同时建立 8 个，任意一秒最多发起 24 次。
  测速包含在内，最多同时 2 次、每秒 6 次，业务请求优先。启用并发时，同一地址列表
  先试一个，200 毫秒后仍未连通再并行试第二个，失败立即补位，成功取消其余尝试。
- 每个提供方、每个测速地址每轮自动检查最多 3 个节点，优先选中路径，其余轮换。
  后台一次只测 1 个，两次启动至少间隔 2 秒。手动测速仍可覆盖整组。
- 按本核心建立的 TCP 连接采集系统重传计数。10 秒内重传至少 12 个包且占比达到
  20% 时，暂停新的自动检查 60 秒。持续高重传会延长暂停。恢复后按原计划检查，
  不补跑积压任务。跳过的检查不计节点失败。

普通 Wi-Fi 沿用原有并发设置。保护不限制已建立连接的传输速度、UDP、回环和私网访问。
Fishport 的自动测速也受上述调度约束，厂商独立进程内的套接字不计入核心拨号限额。
无需修改 YAML、DNS、系统网络服务顺序或共享规则。

## Mac 增强热点共享与旁路由

`2026111702` 提供两个独立的网络设置项，均默认开启；用户手动关闭的选择会保存。
条件未就绪时显示等待，节点切换、监听重新开启和核心重新连接会保留共享意图。

- **增强热点共享**从 macOS 互联网共享读取每个共享网桥的实际网关和子网。
  Wi-Fi 和雷雳可以同时共享。每个网桥独立维护 DNS 和转发规则，增减共享端口或
  重新分配网段后自动更新。客户端使用自动获取的 IP 和 DNS，HTTP 代理选「关闭」。
  网络设置优先显示 Wi-Fi 热点的当前 IP。
- **旁路由模式**：自动识别当前私有局域网，也可选择本机地址。同一局域网的客户端
  将网关和 DNS 设置为页面显示的 Mac IP 地址即可使用；不要求开启 macOS 互联网共享。
  IPv4 可独立工作；局域网、TUN 和 DNS 均具备 IPv6 条件时提供 IPv6。客户端的 IPv6
  默认网关也必须指向 Mac，仅修改 IPv4 网关不会接管另一个路由器提供的 IPv6 路径。

两种模式复用原生核心，不依赖 Python 或额外开机服务，不接管路由器 DHCP/RA。
仅维护自身 PF anchors，保留 aTrust 规则和主机流量排除。运行时保持五秒恢复周期，
等待条件时降为六十秒检查；缓存共享配置与桥接信息并读取原生 PF/路由状态，减少
稳定状态的外部命令。除上述 Fishport 线路外，自动测速只合并同节点、同测试契约下仍在进行的请求，不缓存
完成结果；手动测速及动态代理组保持独立，测速间隔和 lazy 设置不变。

核心子模块固定到 `othercat/Clash.Meta` 的已发布提交，集成分支为 `FlClash-custom`。
该分支保留本版实际验证的上游基线，不自动跟随其他上游分支。首次获取源码使用：

```sh
git clone --recurse-submodules https://github.com/othercat/FlClash.git
```

当前源码与 `2026111702` 已验证的 65 个改动文件摘要一致；447 项 Flutter 测试、
原生核心测试及共享/测速竞态检查通过。Mac 热点网页、用户切换到可用节点后的 App Store
更新及两种模式的 DNS 后端检查通过。新版 aTrust 连接共存/退出恢复、真实旁路由客户端、
IPv6 端到端及其他实体设备仍待验收，不能由编译或本机 DNS 检查推断通过。
Windows 包尚不包含本轮 Mac 网关功能。进展见 [#2](https://github.com/othercat/FlClash/issues/2)
和 [#3](https://github.com/othercat/FlClash/issues/3)，两项保持开放。
