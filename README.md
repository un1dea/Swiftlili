<div align="center">

<img src="docs/icon.png" alt="Swiftlili 图标" width="128" height="128" />

# Swiftlili

### 为 macOS 打造的第三方哔哩哔哩客户端

**原生 AppKit + SwiftUI · Apple 液态玻璃风格 · Apple Silicon / Intel 双架构**

一个更贴近 macOS 原生体验的哔哩哔哩客户端：简洁、轻量，并针对桌面端浏览与播放体验进行设计。

</div>

> [!IMPORTANT]
> **Swiftlili 是非官方开源客户端。**
> 本项目与哔哩哔哩（bilibili）及其关联公司无关，仅供学习与交流。使用前请遵守当地法律法规及哔哩哔哩服务条款。

## 界面预览

### 首页

响应式视频卡片、原生侧栏与沉浸式窗口布局；卡片上直接显示播放、弹幕、评论数量。深色与浅色外观都做了适配。

<p align="center">
  <img src="https://resource.datagoer.com/res/swiftlili/home-dark.png" alt="首页（深色）" width="49%" />
  <img src="https://resource.datagoer.com/res/swiftlili/home-light.png" alt="首页（浅色）" width="49%" />
</p>

### 视频播放

AVFoundation 硬件解码播放；滚动弹幕、顶部 / 底部固定弹幕与高级弹幕同屏渲染，右侧栏是评论、相关推荐与选集。

![Swiftlili 视频播放](https://resource.datagoer.com/res/swiftlili/video.png)

### 直播

直播间的实时消息既出现在右侧栏，也会作为弹幕在画面上滚动；离开直播间后画面可继续在小窗里播放。

![Swiftlili 直播间](https://resource.datagoer.com/res/swiftlili/live.png)

### 登录

支持扫码登录与手机号 + 短信验证码登录两种方式。短信登录会先弹出哔哩哔哩的安全验证，通过后才发送验证码。

<p align="center">
  <img src="docs/screenshots/login-qr.png" alt="扫码登录" width="32%" />
  <img src="docs/screenshots/login-sms.png" alt="短信验证码登录" width="32%" />
</p>

## 功能

### 浏览与内容

- 首页推荐与热门视频
- 动态、关注、收藏、历史记录与稍后再看
- 历史记录可按 **全部 / 视频 / 直播** 筛选
- 视频、UP 主、直播间三类搜索，带搜索联想与本地搜索历史（回车才触发搜索）
- UP 主主页：投稿、动态；正在直播时头像带“直播中”标识，点击直接进入直播间
- 直播：分区列表、直播间播放、实时弹幕 / 礼物 / SC 消息
- 右侧栏：评论、相关推荐、选集（分 P / 合集），可调整宽度、可折叠
- 视频列表显示播放量、弹幕数与评论数（接口提供时）

### 视频播放

- 基于系统 AVFoundation 的视频播放（硬件解码，点播经本机 HLS 桥实现边下边播）
- 清晰度切换、倍速播放（0.5x–2x），弹幕速度随倍速同步
- 音量控制（悬停展开的横向音量条）
- 原生全屏、小窗播放（Mini Player，直播也可挂小窗）
- 播放进度记录

### 弹幕与评论

- 滚动弹幕（DanmakuKit）、顶部 / 底部固定弹幕，以及高级弹幕（定位、渐隐、旋转）
- 发送弹幕；自己发的弹幕一定显示，并带白色描边便于辨认
- 显示区域、字号、透明度、屏蔽词与按类型 / 权重的过滤
- 直播间聊天消息同步以弹幕形式滚动
- 评论分页与楼中楼，评论图片、表情、点赞、回复与删除

### macOS 原生体验

- AppKit 窗口外壳（`NSSplitViewController` + `NSToolbar`）加 SwiftUI 内容，侧栏 / 内容 / 右侧栏三栏布局
- 支持浅色、深色与跟随系统外观
- 扫码登录、手机号 + 短信验证码登录，以及登录状态恢复
- 图片缓存
- 可关闭卡片悬停效果
- Universal Binary，同时支持 Apple Silicon 与 Intel Mac

## 系统要求

| 项目 | 要求 |
| --- | --- |
| 操作系统 | macOS 12 Monterey 或更高版本 |
| 处理器 | Apple Silicon 或 Intel |
| 账号 | 部分功能需要登录哔哩哔哩账号 |

> [!NOTE]
> 在支持 Apple 最新界面能力的系统上，可以获得完整的液态玻璃视觉效果；较早版本的 macOS 会自动使用相匹配的系统材质与外观。

## 安装

1. 从 **Releases** 下载最新的 `Swiftlili.dmg`。
2. 打开 DMG。
3. 将 **Swiftlili** 拖入“应用程序”文件夹。
4. 从“应用程序”中启动 Swiftlili。

### macOS 阻止首次启动怎么办？

当前发布包使用匿名 **ad-hoc 签名**，尚未经过 Apple Developer ID 公证，因此 macOS 可能会阻止首次启动。

你可以前往：

**系统设置 → 隐私与安全性 → 仍要打开**

或者在终端执行：

```bash
sudo xattr -rd com.apple.quarantine /Applications/Swiftlili.app
```

> [!WARNING]
> 请仅对从本项目官方 Releases 下载且确认来源可信的安装包执行上述命令。

## 从源码构建

### 开发环境

- Xcode 16 或更高版本
- Swift 6.1 工具链
- macOS 12 或更高版本

### 使用 Xcode 运行

1. 克隆仓库。
2. 使用 Xcode 打开 `Swiftlili.xcodeproj`。
3. 选择 **Swiftlili** Scheme。
4. 选择 **My Mac** 并运行。

项目不依赖额外的播放组件：播放使用系统的 AVFoundation。弹幕使用 Swift Package **DanmakuKit**，Xcode 首次打开时会自动拉取。

### 命令行构建 Universal Release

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

## 技术栈

| 类别 | 技术 |
| --- | --- |
| UI | AppKit 窗口外壳 + SwiftUI 内容；列表使用 AppKit |
| 语言 | Swift |
| 并发 | Swift Concurrency |
| 视频播放 | AVFoundation（`AVPlayer` + 本机 HLS 桥 `LocalHLSBridge`） |
| 弹幕 | DanmakuKit（滚动 / 顶部 / 底部弹幕）、Core Animation（简洁弹幕 `Player/SimpleDanmaku.swift`、高级弹幕 `Player/SpecialDanmaku.swift`） |
| 数据来源 | 哔哩哔哩 Web API |
| 共享层 | 本地 Swift Package `Packages/SwiftliliKit`：接口、登录、WBI 签名、弹幕 / 直播协议、本机 HLS 桥，macOS 与 iOS / iPadOS 共用 |
| iOS / iPadOS（开发中） | `iOS/` 目录，同一工程内的 `Swiftlili-iOS` target：iPhone 底部标签栏、iPad 侧栏 + 详情；自绘播放器（手势调进度 / 亮度 / 音量、全屏、画中画、AirPlay）；弹幕（滚动 / 顶部 / 底部 / 高级弹幕、发送弹幕）；评论与回复、图片大图预览；直播间；搜索（含直播间）；历史记录（含直播）；播放记录上报 |

## 隐私与账号安全

- 登录凭据保存在当前 Mac 的本地存储中，不会上传到项目作者的服务器。
- 项目不会要求用户提交哔哩哔哩账号密码。
- 登录通过哔哩哔哩官方的二维码或短信验证码流程完成，应用不会接触你的账号密码。
- 第三方接口可能随哔哩哔哩服务调整而发生变化，因此部分功能可能暂时不可用。

## 免责声明

Swiftlili 不提供、存储或分发任何视频内容。

所有视频内容、账号数据与网络服务均由哔哩哔哩提供，相关商标与版权归各自权利人所有。使用本项目产生的风险由使用者自行承担。
