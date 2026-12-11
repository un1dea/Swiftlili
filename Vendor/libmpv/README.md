# libmpv（Vendor）

来源：**[media-kit/libmpv-darwin-build](https://github.com/media-kit/libmpv-darwin-build)** v0.7.3，
产物名 `libmpv-libs_v0.7.3_macos-universal-video-default.tar.gz`
（`media_kit` 在 macOS 上打包的就是这一份，PiliNara/PiliPlus 亦同源）。

| 项 | 值 |
| --- | --- |
| 架构 | `x86_64` + `arm64`（通用二进制，Intel / Apple 芯片都覆盖） |
| libmpv 版本 | 0.36.0（客户端 API 2.1） |
| 许可证 | 构建参数含 **`-Dgpl=false`** ⇒ 已排除 GPL-only 文件，属 **LGPL**，不会给本项目带来 GPL 义务 |
| 音频输出 | `-Dcoreaudio=enabled` |
| 硬件解码 | `-Dvideotoolbox-gl=enabled` |

## 关键构建特性（决定了集成方式，别猜）

1. **`-Dmacos-cocoa-cb=disabled`** ⇒ **mpv 不能自己渲染到窗口**。
   因此**不要**使用 `wid`（嵌窗口）那条路 —— 那会得到黑屏。
   必须由 App 提供渲染目标：`mpv_render_context_create`。
2. **视频渲染走软件渲染后端**：`MPV_RENDER_API_TYPE_SW` 实测可用。
   早前的 OpenGL 路线（`MPV_RENDER_API_TYPE_OPENGL`）在本项目里两版都黑屏
   （GL 上下文/显示链不可靠），软件渲染出帧稳定，故采用后者。
   代价：色彩转换与缩放都在 CPU 上单线程做，比 GPU 渲染费 CPU。
3. `rubberband` 为 disabled，倍速的时间伸缩走 **`scaletempo2`**（实测足够）。

## 用法

- 头文件在 `include/`，`module.modulemap` 导出 `MpvClient` / `MpvRender` 两个模块。
- 链接：`-L Vendor/libmpv/lib -lmpv`，运行时 rpath 指向同一目录。
