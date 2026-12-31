<div align="center">

<img src="docs/icon.png" alt="Swiftlili 图标" width="120" height="120" />

# Swiftlili

**第三方哔哩哔哩原生客户端 · Mac / iPhone / iPhone Duo / iPad / Apple TV**

原生 AppKit / UIKit + SwiftUI · 液态玻璃风格 · 四种设备，一套共享核心

[界面预览](#界面预览) · [功能](#功能) · [安装](#安装) · [从源码构建](#从源码构建) · [隐私](#隐私与账号安全) · [交流群](#tg-交流群)

<br />

<img src="docs/screenshots/hero.png" alt="Swiftlili 在 Apple TV、MacBook、iPad Pro、iPhone Duo 与 iPhone 上的界面" width="100%" />

</div>

> [!IMPORTANT]
> **Swiftlili 是非官方开源客户端。**
> 本项目与哔哩哔哩（bilibili）及其关联公司无关，仅供学习与交流。使用前请遵守当地法律法规及哔哩哔哩服务条款。

## 界面预览

[macOS](#macos-端) · [iOS](#ios-端) · [tvOS](#tvos-端) · [登录](#登录)

<sub>截图中的账号、观看记录和关注列表为演示数据，视频与番剧均为哔哩哔哩公开内容，版权归原作者所有。</sub>

### macOS 端

侧栏、内容、右侧栏三栏布局。首页顶部是“继续观看”，侧栏直接列出常看的 UP 主，有更新或正在直播会有标记。

<img src="docs/screenshots/mac-home.png" alt="Mac 首页：继续观看与为你推荐" width="100%" />

**视频播放**：滚动、固定与高级弹幕，右侧栏切换评论和相关推荐；离开视频页后画面在小窗里继续播放。

<img src="docs/screenshots/mac-video.png" alt="Mac 视频页：播放器、弹幕与相关推荐" width="100%" />

**番剧、榜单与关注**：番剧发现页的大图铺到窗口顶部；榜单六个栏目各有版式；关注页左侧选 UP 主，右侧看投稿和动态。

<img src="docs/screenshots/mac-bangumi.png" alt="Mac 番剧发现页" width="100%" />

<p align="center">
  <img src="docs/screenshots/mac-chart.png" alt="Mac 榜单：综合热门" width="49%" />
  <img src="docs/screenshots/mac-following.png" alt="Mac 关注页：全部动态" width="49%" />
</p>

### iOS 端

#### iPhone

首页、听视频时的黑胶唱机、番剧发现页，浅色与深色外观均有适配。

<img src="docs/screenshots/iphone.png" alt="iPhone：首页、视频页、听视频、番剧" width="100%" />

#### iPhone Duo

合上、展开、半折叠三种形态各有布局。

<img src="docs/screenshots/duo.png" alt="iPhone Duo：合上时的榜单页、展开时的关注页、半折叠时的播放页" width="100%" />

- **合上**：状态栏和系统工具栏在右侧一列，内容贴到顶；视频页和直播间在侧边提供播放 / 暂停与全屏按钮。
- **展开**：按 iPad 的思路分栏，视频页左边播放与简介、右边相关推荐 / 评论。
- **半折叠**：上屏播放视频，下屏是常驻控制面板，面板上沿有随画面取色的微光。需要 iOS 27.1 的铰链 API，较低系统保持普通 iPhone 布局。

#### iPad

横屏下播放器与相关推荐 / 评论并排；导航是右下角的竖排标签栏，窗口变窄时移到底部。

<img src="docs/screenshots/ipad.png" alt="iPad Pro：首页与视频页" width="100%" />

### tvOS 端

为遥控器与焦点操作设计的大屏界面：首页、番剧详情与选集、播放与弹幕。

<p align="center">
  <img src="docs/screenshots/tv-home.png" alt="Apple TV 首页" width="49%" />
  <img src="docs/screenshots/tv-bangumi.png" alt="Apple TV 番剧详情与选集" width="49%" />
</p>

<p align="center">
  <img src="docs/screenshots/tv-player.png" alt="Apple TV 播放与弹幕" width="49%" />
  <img src="docs/screenshots/tv-dynamic.png" alt="Apple TV 动态" width="49%" />
</p>

### 登录

支持扫码登录与手机号 + 短信验证码登录。短信登录会先弹出哔哩哔哩的安全验证，通过后才发送验证码。

<p align="center">
  <img src="docs/screenshots/login-qr.png" alt="扫码登录" width="32%" />
  <img src="docs/screenshots/login-sms.png" alt="短信验证码登录" width="32%" />
</p>

## 功能

### 全平台

**浏览与内容**

- 首页推荐、番剧（发现、索引、排行与放送时间表）、热门 / 榜单（Mac 与 iPhone / iPad 有综合热门、每周必看、入站必刷、排行榜、全站音乐榜、手游热榜六个栏目）
- 动态、关注、收藏夹、历史记录与稍后再看；历史可按 **全部 / 视频 / 直播** 筛选，Mac 与 iPhone / iPad 可删除单条记录
- Mac 与 iPhone / iPad 支持发动态（可带表情、图片和 @）、消息中心（回复我的、@ 我的、收到的赞）、专栏阅读、收藏夹管理、追番 / 追剧，首页可对内容或 UP 主标记“不感兴趣”
- 视频、番剧、影视、UP 主、直播间五类搜索，带搜索联想与本地搜索历史
- UP 主主页：投稿、动态、关注列表，合集与系列（Mac 与 iPhone / iPad）；正在直播时头像带“直播中”标识，点击直接进入直播间
- 直播：分区列表、直播间播放、画质切换、实时弹幕 / 礼物 / SC 消息
- 评论分页与楼中楼，评论图片大图预览、表情、点赞、回复与删除，视频笔记查看

**播放**

- 基于系统 AVFoundation 的硬件解码播放，点播经本机 HLS 桥（`LocalHLSBridge`）把 B 站 DASH 音视频转成 HLS 边下边播
- 清晰度切换（显示当前实际画质），设备支持时可选 4K、HDR 与杜比视界
- 倍速播放（0.5x–2x），弹幕速度随倍速同步
- 进度条显示缓冲进度；Mac 与 iPhone / iPad 上拖动时可预览画面缩略图
- 播放进度与观看历史上报，下次打开同一视频接着看
- 视频章节、CC / AI 字幕；Mac 与 iPhone / iPad 支持视频内的评分和投票卡片
- 长时间断网后，点播和直播在网络恢复时自动接着播

**弹幕**

- 滚动弹幕、顶部 / 底部固定弹幕，以及高级弹幕（定位、渐隐、旋转）
- Mac 与 iPhone / iPad 支持发送弹幕（颜色、模式、字号）
- 显示区域、字号、透明度、屏蔽词与按类型 / 权重的过滤；Mac 与 iPhone / iPad 可同步 B 站账号的屏蔽列表
- 直播间聊天消息同步以弹幕形式滚动，Mac 与 iPhone / iPad 可发送弹幕和表情，聊天区显示礼物图、大航海与荣耀等级图标

**登录**

- 扫码登录与手机号 + 短信验证码登录（因平台而异），登录状态自动恢复

### iPhone / iPad

- **iPhone**：底部玻璃标签栏（首页 / 榜单 / 番剧 / 关注 / 我的）；**iPad**：右下角竖排标签栏，窄窗口时移到底部
- 液态玻璃设计：iOS 26 及以上使用系统 `glassEffect`，较低版本自动回退为系统材质
- **听视频**模式：黑胶唱片界面，适合后台收听
- 自绘播放器：横滑调进度、左半屏竖滑调亮度、右半屏竖滑调音量，全屏、画中画、AirPlay
- 图标与控件颜色会根据画面明暗自适应；视频顶部有随画面取色的**微光**效果
- 全屏是原地布局动画；iPhone 仅在视频 / 直播页可横屏并自动全屏，iPad 处处可旋转
- 列表基于 `UICollectionView`，滚动流畅；标签切换使用自绘分页与玻璃标签轨道
- 开屏动画与分层触感反馈
- **定时关闭**，视频快结束时提示即将播放的下一个
- 播放界面可选玻璃或传统样式
- 视频页简介可折叠，标题下方显示播放量、弹幕数与发布时间

### macOS

- AppKit 窗口外壳（`NSSplitViewController` + `NSToolbar`）加 SwiftUI 内容，侧栏 / 内容 / 右侧栏三栏布局，右侧栏可调整宽度、可折叠
- 原生全屏、小窗播放（Mini Player，直播也可挂小窗）
- 悬停展开的横向音量条、长按倍速
- 支持浅色、深色与跟随系统外观
- 图片缓存、封面悬停预览与可关闭的卡片悬停效果
- 播放控制栏可选玻璃或传统样式
- Universal Binary，同时支持 Apple Silicon 与 Intel Mac

### Apple TV

- 章节、字幕与断网自动恢复
- 顶部标签栏：首页、热门、动态、关注、直播、番剧、资料库、搜索、账号
- 焦点驱动的海报与卡片布局，支持选集、清晰度切换与续播
- 设备支持 HEVC 硬件解码时优先使用 HEVC

## 系统要求

| 平台 | 要求 |
| --- | --- |
| macOS | macOS 12 Monterey 或更高版本，Apple Silicon 或 Intel |
| iPhone / iPad | iOS / iPadOS 16 或更高版本；iOS 26 及以上可获得完整的液态玻璃效果 |
| Apple TV | tvOS 17 或更高版本 |
| 账号 | 部分功能（历史、收藏、动态、发弹幕、评论等）需要登录哔哩哔哩账号 |

## 安装

### macOS

1. 从 **Releases** 下载最新的 `Swiftlili-x.y.z-macOS.dmg`（Apple Silicon 与 Intel 通用）。
2. 打开 DMG，将 **Swiftlili** 拖入“应用程序”文件夹。
3. 从“应用程序”中启动 Swiftlili。

当前发布包使用匿名 **ad-hoc 签名**，尚未经过 Apple Developer ID 公证，因此 macOS 可能会阻止首次启动。你可以前往 **系统设置 → 隐私与安全性 → 仍要打开**，或者在终端执行：

```bash
sudo xattr -rd com.apple.quarantine /Applications/Swiftlili.app
```

> [!WARNING]
> 请仅对从本项目官方 Releases 下载且确认来源可信的安装包执行上述命令。

### iPhone / iPad

Releases 中提供**未签名**的 `Swiftlili-x.y.z-iOS.ipa`，包内不含任何开发者证书、团队 ID 或描述文件，需要你用自己的 Apple ID 重签后安装，例如：

- [AltStore](https://altstore.io) 或 [SideStore](https://sidestore.io)
- [Sideloadly](https://sideloadly.io)
- 已越狱或支持 TrollStore 的设备可直接安装

> [!NOTE]
> 使用免费 Apple ID 重签的应用有效期为 7 天，到期后需要重新签名。也可以直接用 Xcode 从源码安装到自己的设备，见下文。

### Apple TV

tvOS 的安装包同样是 IPA（`Swiftlili-x.y.z-tvOS.ipa`），未签名。可用 [Sideloadly](https://sideloadly.io) 等工具以自己的 Apple ID 重签安装，也可以直接用 Xcode 运行 **Swiftlili-tvOS** Scheme。

## 从源码构建

### 开发环境

- Xcode 26 或更高版本（应用图标使用 Icon Composer 格式，液态玻璃需要 iOS 26 SDK）
- Swift 6.1 工具链

### macOS

1. 克隆仓库，用 Xcode 打开 `Swiftlili.xcodeproj`。
2. 选择 **Swiftlili** Scheme 与 **My Mac**，运行。

命令行构建 Universal Release：

```bash
xcodebuild \
  -project Swiftlili.xcodeproj \
  -scheme Swiftlili \
  -configuration Release \
  -destination 'generic/platform=macOS' \
  -derivedDataPath ./DerivedDataRelease \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  DEVELOPMENT_TEAM='' \
  ONLY_ACTIVE_ARCH=NO \
  ARCHS='arm64 x86_64' \
  clean build
```

### iPhone / iPad

1. 选择 **Swiftlili-iOS** Scheme，在模拟器上可直接运行。
2. 要装到真机，需要配置你自己的签名：把 `Config/Local.xcconfig.example` 复制为 `Config/Local.xcconfig`，填入你的 Apple 开发者团队 ID。该文件已被 `.gitignore` 忽略，不会被提交。

   ```
   DEVELOPMENT_TEAM = YOUR_TEAM_ID
   ```

3. 构建未签名的 Release 包（用于自行打包 IPA）：

   ```bash
   xcodebuild \
     -project Swiftlili.xcodeproj \
     -scheme Swiftlili-iOS \
     -configuration Release \
     -destination 'generic/platform=iOS' \
     -derivedDataPath ./DerivedDataIOS \
     CODE_SIGNING_ALLOWED=NO \
     CODE_SIGNING_REQUIRED=NO \
     CODE_SIGN_IDENTITY='' \
     DEVELOPMENT_TEAM='' \
     build
   ```

   把生成的 `Swiftlili.app` 放进名为 `Payload` 的文件夹，压缩后将扩展名改为 `.ipa` 即可。

### Apple TV

选择 **Swiftlili-tvOS** Scheme，在模拟器上可直接运行；装到 Apple TV 需按上文配置签名。

项目不依赖额外的播放组件：播放使用系统的 AVFoundation。弹幕为项目自带实现，没有第三方依赖。

## 技术栈

| 类别 | 技术 |
| --- | --- |
| 语言与并发 | Swift、Swift Concurrency |
| macOS UI | AppKit 窗口外壳 + SwiftUI 内容；长列表使用 AppKit |
| iOS / iPadOS UI | SwiftUI + UIKit：`UICollectionView`（compositional + diffable）列表、自绘 `UIScrollView` 分页与标签轨道；iOS 26 `glassEffect`，低版本回退 `ultraThinMaterial` |
| tvOS UI | UIKit：焦点引擎、`UICollectionView` |
| 视频播放 | AVFoundation（`AVPlayer` + 本机 HLS 桥 `LocalHLSBridge`）；iOS 端支持画中画与 AirPlay |
| 弹幕 | Core Animation 自研弹幕层（滚动 / 顶部 / 底部与高级弹幕） |
| 数据来源 | 哔哩哔哩 Web API（含 WBI 签名、直播间 WebSocket） |
| 共享层 | 本地 Swift Package `Packages/SwiftliliKit`：接口、登录、播放服务、模型、直播弹幕协议，各平台共用 |

## 隐私与账号安全

- 登录凭据保存在当前设备的本地存储中，不会上传到项目作者的服务器。
- 项目不会要求用户提交哔哩哔哩账号密码；登录通过哔哩哔哩官方的二维码或短信验证码流程完成，应用不会接触你的账号密码。
- 发布的安装包不包含开发者的任何个人信息、证书或团队标识。
- 第三方接口可能随哔哩哔哩服务调整而发生变化，因此部分功能可能暂时不可用。

## 免责声明

Swiftlili 不提供、存储或分发任何视频内容。

所有视频内容、账号数据与网络服务均由哔哩哔哩提供，相关商标与版权归各自权利人所有。使用本项目产生的风险由使用者自行承担。

## TG 交流群

欢迎加入 Telegram 交流群反馈问题、提建议：<https://t.me/+VkeW6BCuUh5kNDQ5>

<p align="center">
  <img src="docs/telegram-qr.png" alt="Swiftlili Telegram 交流群二维码" width="240" />
</p>
