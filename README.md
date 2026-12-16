<div align="center">

<img src="docs/icon.png" alt="Swiftlili 图标" width="128" height="128" />

# Swiftlili

### 第三方哔哩哔哩原生客户端 · macOS / iPhone / iPad

**原生 AppKit / UIKit + SwiftUI · Apple 液态玻璃风格 · 两个 App 共用一个 API / Core 包**

简洁、轻量、贴近系统原生体验：Mac 上是侧栏 + 工具栏的桌面应用，iPhone / iPad 上是手势与玻璃质感的移动应用。

</div>

> [!IMPORTANT]
> **Swiftlili 是非官方开源客户端。**
> 本项目与哔哩哔哩（bilibili）及其关联公司无关，仅供学习与交流。使用前请遵守当地法律法规及哔哩哔哩服务条款。

## 目录

- [界面预览](#界面预览)
- [功能](#功能)
- [系统要求](#系统要求)
- [安装](#安装)
- [从源码构建](#从源码构建)
- [技术栈](#技术栈)
- [隐私与账号安全](#隐私与账号安全)

## 界面预览

### iPhone / iPad

<p align="center">
  <img src="docs/screenshots/ios-home.png" alt="首页" width="24%" />
  <img src="docs/screenshots/ios-video.png" alt="视频页（浅色）" width="24%" />
  <img src="docs/screenshots/ios-video-dark.png" alt="视频页（深色）" width="24%" />
  <img src="docs/screenshots/ios-search.png" alt="搜索" width="24%" />
</p>

首页是双列视频卡片，搜索框在页面内，随列表滚动收成圆钮；卡片上直接显示播放量与弹幕数。底部是玻璃质感的标签栏，iPad 则使用侧栏 + 详情布局。视频页顶部是自绘播放器，下方是标题、简介、互动按钮，以及「相关推荐 / 评论」分页。深色与浅色外观都做了适配。

### macOS

#### 首页

响应式视频卡片、原生侧栏与沉浸式窗口布局；卡片上直接显示播放、弹幕、评论数量。

<p align="center">
  <img src="https://resource.datagoer.com/res/swiftlili/home-dark.png" alt="首页（深色）" width="49%" />
  <img src="https://resource.datagoer.com/res/swiftlili/home-light.png" alt="首页（浅色）" width="49%" />
</p>

#### 视频播放

AVFoundation 硬件解码播放；滚动弹幕、顶部 / 底部固定弹幕与高级弹幕同屏渲染，右侧栏是评论、相关推荐与选集。

![Swiftlili 视频播放](https://resource.datagoer.com/res/swiftlili/video.png)

#### 直播

直播间的实时消息既出现在右侧栏，也会作为弹幕在画面上滚动；离开直播间后画面可继续在小窗里播放。

![Swiftlili 直播间](https://resource.datagoer.com/res/swiftlili/live.png)

#### 登录

支持扫码登录与手机号 + 短信验证码登录两种方式。短信登录会先弹出哔哩哔哩的安全验证，通过后才发送验证码。

<p align="center">
  <img src="docs/screenshots/login-qr.png" alt="扫码登录" width="32%" />
  <img src="docs/screenshots/login-sms.png" alt="短信验证码登录" width="32%" />
</p>

## 功能

### 两端共有

**浏览与内容**

- 首页推荐、热门视频、番剧（含放送时间表与排行）
- 动态、关注、收藏夹、历史记录与稍后再看；历史可按 **全部 / 视频 / 直播** 筛选
- 视频、番剧、UP 主、直播间四类搜索，带搜索联想与本地搜索历史
- UP 主主页：投稿、动态、关注列表；正在直播时头像带“直播中”标识，点击直接进入直播间
- 直播：分区列表、直播间播放、画质切换、实时弹幕 / 礼物 / SC 消息
- 评论分页与楼中楼，评论图片大图预览、表情、点赞、回复与删除

**播放**

- 基于系统 AVFoundation 的硬件解码播放，点播经本机 HLS 桥（`LocalHLSBridge`）把 B 站 DASH 音视频转成 HLS 边下边播
- 清晰度切换（显示当前实际画质）、倍速播放（0.5x–2x），弹幕速度随倍速同步
- 进度条显示缓冲进度，预读缓冲限制在约 30 秒；可在设置中调整起播缓冲
- **仅听音频**模式：黑胶唱片界面，适合后台听视频
- 播放进度与观看历史上报，下次打开同一视频接着看

**弹幕**

- 滚动弹幕、顶部 / 底部固定弹幕，以及高级弹幕（定位、渐隐、旋转）
- 发送弹幕（颜色、模式、字号）；自己发的弹幕一定显示，并带白色描边
- 显示区域、字号、透明度、屏蔽词与按类型 / 权重的过滤
- 直播间聊天消息同步以弹幕形式滚动

**登录**

- 扫码登录（macOS）、手机号 + 短信验证码登录（两端），登录状态自动恢复

### iPhone / iPad

- **iPhone**：底部玻璃标签栏（首页 / 热门 / 番剧 / 动态 / 我的）；**iPad**：侧栏 + 详情布局，竖屏覆盖、横屏并排，并记住侧栏显隐
- 液态玻璃设计：iOS 26 及以上使用系统 `glassEffect`，较低版本自动回退为系统材质
- 自绘播放器：横滑调进度、左半屏竖滑调亮度、右半屏竖滑调音量，全屏、画中画、AirPlay
- 图标与控件颜色会根据画面明暗自适应；视频顶部有随画面取色的**微光**效果
- 全屏是原地布局动画；iPhone 仅在视频 / 直播页可横屏并自动全屏，iPad 处处可旋转
- 列表基于 `UICollectionView`，滚动流畅；标签切换使用自绘分页与玻璃标签轨道
- 启动页与分层触感反馈
- 视频页简介可折叠，标题下方显示 UP 主、播放量、弹幕数与评论数

### macOS

- AppKit 窗口外壳（`NSSplitViewController` + `NSToolbar`）加 SwiftUI 内容，侧栏 / 内容 / 右侧栏三栏布局，右侧栏可调整宽度、可折叠
- 原生全屏、小窗播放（Mini Player，直播也可挂小窗）
- 悬停展开的横向音量条、长按倍速
- 支持浅色、深色与跟随系统外观
- 图片缓存与可关闭的卡片悬停效果
- Universal Binary，同时支持 Apple Silicon 与 Intel Mac

## 系统要求

| 平台 | 要求 |
| --- | --- |
| macOS | macOS 12 Monterey 或更高版本，Apple Silicon 或 Intel |
| iPhone / iPad | iOS / iPadOS 16 或更高版本；iOS 26 及以上可获得完整的液态玻璃效果 |
| 账号 | 部分功能（历史、收藏、动态、发弹幕、评论等）需要登录哔哩哔哩账号 |

## 安装

### macOS

1. 从 **Releases** 下载最新的 `Swiftlili.dmg`。
2. 打开 DMG，将 **Swiftlili** 拖入“应用程序”文件夹。
3. 从“应用程序”中启动 Swiftlili。

当前发布包使用匿名 **ad-hoc 签名**，尚未经过 Apple Developer ID 公证，因此 macOS 可能会阻止首次启动。你可以前往 **系统设置 → 隐私与安全性 → 仍要打开**，或者在终端执行：

```bash
sudo xattr -rd com.apple.quarantine /Applications/Swiftlili.app
```

> [!WARNING]
> 请仅对从本项目官方 Releases 下载且确认来源可信的安装包执行上述命令。

### iPhone / iPad

Releases 中提供**未签名**的 `Swiftlili-x.y.z-unsigned.ipa`，包内不含任何开发者证书、团队 ID 或描述文件，需要你用自己的 Apple ID 重签后安装，例如：

- [AltStore](https://altstore.io) 或 [SideStore](https://sidestore.io)
- [Sideloadly](https://sideloadly.io)
- 已越狱或支持 TrollStore 的设备可直接安装

> [!NOTE]
> 使用免费 Apple ID 重签的应用有效期为 7 天，到期后需要重新签名。也可以直接用 Xcode 从源码安装到自己的设备，见下文。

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

项目不依赖额外的播放组件：播放使用系统的 AVFoundation。弹幕使用 Swift Package **DanmakuKit**，Xcode 首次打开时会自动拉取。

## 技术栈

| 类别 | 技术 |
| --- | --- |
| 语言与并发 | Swift、Swift Concurrency |
| macOS UI | AppKit 窗口外壳 + SwiftUI 内容；长列表使用 AppKit |
| iOS / iPadOS UI | SwiftUI + UIKit：`UICollectionView`（compositional + diffable）列表、自绘 `UIScrollView` 分页与标签轨道；iOS 26 `glassEffect`，低版本回退 `ultraThinMaterial` |
| 视频播放 | AVFoundation（`AVPlayer` + 本机 HLS 桥 `LocalHLSBridge`）；iOS 端支持画中画与 AirPlay |
| 弹幕 | macOS：DanmakuKit（滚动 / 顶部 / 底部）+ Core Animation（高级弹幕）；iOS：时间驱动的 CALayer 弹幕层 |
| 数据来源 | 哔哩哔哩 Web API（含 WBI 签名、直播间 WebSocket） |
| 共享层 | 本地 Swift Package `Packages/SwiftliliKit`：接口、登录、播放服务、模型、直播弹幕协议，macOS 与 iOS / iPadOS 共用 |

## 隐私与账号安全

- 登录凭据保存在当前设备的本地存储中，不会上传到项目作者的服务器。
- 项目不会要求用户提交哔哩哔哩账号密码；登录通过哔哩哔哩官方的二维码或短信验证码流程完成，应用不会接触你的账号密码。
- 发布的安装包不包含开发者的任何个人信息、证书或团队标识。
- 第三方接口可能随哔哩哔哩服务调整而发生变化，因此部分功能可能暂时不可用。

## 免责声明

Swiftlili 不提供、存储或分发任何视频内容。

所有视频内容、账号数据与网络服务均由哔哩哔哩提供，相关商标与版权归各自权利人所有。使用本项目产生的风险由使用者自行承担。
