# 双视图球路回放实施计划

**目标** 在已有白球轨迹的项目中，右侧同步显示可拖动的透视图和俯视落点图，允许恢复原片单视图。
**架构** 复用已有台角、时间戳、球心和可复核落台，按真实选段隔离。先从平面标定推算球场投影，再拟合落台前后的局部飞行。无足够证据时降级为落点或空台。
**技术** macOS 15、Swift 6、SwiftUI Canvas。参考 [TT3D 调研](../../tt3d-research.md)，本次不引入新的模型或 Python 依赖。

- [x] 在 Tests/BallFlightSmoke.swift 验证已知相机与抛物线、断轨、缺点、错误标定和排除事件。
- [x] 在 Sources/BallFlight.swift 实现单机位估算，Sources/StudioModel.swift 按复核变化更新缓存。保持原始检测、项目结构、剪点及比分不变。
- [x] 在 Sources/BallView.swift 和 Sources/StudioApp.swift 共享时间播放和绘制双视角，支持拖动、复位、点击落点和收起。更新 build.sh。
- [x] 用原有 1547 项目副本回放、对照原片和两种视角，验证测试及打包，按仓库约定提交并推送。
