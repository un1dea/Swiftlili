<div align="center">

# Swiftlili

### 为 macOS 打造的第三方哔哩哔哩客户端

**原生 SwiftUI · Apple 液态玻璃风格 · Apple Silicon / Intel 双架构**

一个更贴近 macOS 原生体验的哔哩哔哩客户端：简洁、轻量，并针对桌面端浏览与播放体验进行设计。

</div>

> [!IMPORTANT]
> **Swiftlili 是非官方开源客户端。**
> 本项目与哔哩哔哩（bilibili）及其关联公司无关，仅供学习与交流。使用前请遵守当地法律法规及哔哩哔哩服务条款。

## 界面预览

### 首页

响应式视频卡片、原生侧边栏与沉浸式窗口布局，保持一致的 macOS 桌面体验。

![Swiftlili 首页](https://resource.datagoer.com/res/swiftlili/%E9%A6%96%E9%A1%B5.png)

### Apple 液态玻璃风格

适配 Apple 最新液态玻璃设计语言。

同时兼顾浅色、深色模式，以及较早版本 macOS 的视觉表现。

![Swiftlili 液态玻璃首页](https://resource.datagoer.com/res/swiftlili/%E9%A6%96%E9%A1%B5%E6%B6%B2%E6%80%81%E7%8E%BB%E7%92%83.png)

### 原生搜索体验

支持搜索历史、即时联想，以及视频与 UP 主分类搜索，让搜索行为更接近原生桌面应用。

<p align="center">
  <img src="https://resource.datagoer.com/res/swiftlili/%E5%8E%86%E5%8F%B2%E6%90%9C%E7%B4%A2%E8%AE%B0%E5%BD%95.png" alt="历史搜索记录" width="49%" />
  <img src="https://resource.datagoer.com/res/swiftlili/%E6%90%9C%E7%B4%A2UP.png" alt="搜索 UP 主" width="49%" />
</p>

![Swiftlili 搜索联想](https://resource.datagoer.com/res/swiftlili/%E6%90%9C%E7%B4%A2%E8%81%94%E6%83%B3.png)

## 功能

### 浏览与内容

- 首页推荐与热门视频
- 动态、关注、收藏、历史记录与稍后再看
- 直播：分区列表、直播间播放、实时弹幕 / 礼物 / SC 消息
- 右侧栏：评论、相关推荐、选集（分 P / 合集），可调整宽度、可折叠
- 视频与 UP 主搜索
- 搜索联想与本地搜索历史

### 视频播放

- 基于系统 AVFoundation 的视频播放（硬件解码，点播经本机 HLS 桥实现边下边播）
- 清晰度切换
- 倍速播放（0.5x–2x）
- 音量控制
- 全屏播放
- 播放进度记录

### 弹幕与评论

- 弹幕显示与开关
- 发送弹幕
- 独立可折叠评论区
- 评论分页与楼中楼
- 评论图片、点赞、回复与删除

### macOS 原生体验

- SwiftUI 原生界面
- 支持浅色、深色与跟随系统外观
- 二维码登录与登录状态恢复
- 图片缓存
- 低功耗模式
- 减少动画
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
| UI | SwiftUI / AppKit |
| 语言 | Swift |
| 并发 | Swift Concurrency |
| 视频播放 | AVFoundation（`AVPlayer` + 本机 HLS 桥 `LocalHLSBridge`） |
| 弹幕 | DanmakuKit（滚动弹幕）、Core Animation（简洁弹幕，`Player/SimpleDanmaku.swift`） |
| 数据来源 | 哔哩哔哩 Web API |

## 隐私与账号安全

- 登录凭据保存在当前 Mac 的本地存储中，不会上传到项目作者的服务器。
- 项目不会要求用户提交哔哩哔哩账号密码。
- 登录通过哔哩哔哩二维码流程完成。
- 第三方接口可能随哔哩哔哩服务调整而发生变化，因此部分功能可能暂时不可用。

## 免责声明

Swiftlili 不提供、存储或分发任何视频内容。

所有视频内容、账号数据与网络服务均由哔哩哔哩提供，相关商标与版权归各自权利人所有。使用本项目产生的风险由使用者自行承担。
