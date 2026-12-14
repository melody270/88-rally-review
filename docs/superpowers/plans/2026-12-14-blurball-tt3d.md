# 白球轨迹和落台复核实施计划

> **For agentic workers:** Use superpowers:subagent-driven-development. Steps use checkboxes.

**目标** 在关键事件菜单主动扫描选段，在原片查看白球拖尾，核对来自原有规则和 TT3D 的落台候选。
**架构** 在后台依次执行三帧 Core ML 推理和二维分段，保留原始时间戳。候选合并进入既有事件轨，扫描不改变回合和比分。
**技术** Swift 6、macOS 15、AVFoundation、Core ML、AppKit。依据见 [TT3D 调研](../../tt3d-research.md)。

## 验收约束

模型由用户本机提供。无权重时仍能执行普通扫描。原片和权重不上传。以单一需求验证后提交推送到新分支。

### 1. 检测和选球

- [x] 在 Sources/BlurBallDetector.swift 实现按范围采样和三帧推理，输出归一化 BallSample。按台面距离及连续运动选择目标球。支持取消、无声、旋转方向和缺帧。
- [x] 编译真实模型，用视频片段检查样本按原片时间递增、无越界、无跨选段补点。

### 2. 分段与融合

- [x] 在 Sources/TT3DSegmentation.swift、Sources/BallLanding.swift 复用 Swift 二维曲线拟合，并在同一轨迹上运行 PointDetector.timelineEvents。用同侧时序匹配去重，一致和单路证据分别标记。
- [x] 用 Tests/BallLandingSmoke.swift 检查近邻、断轨、排除、单路分歧和已有事件保留。

### 3. 编辑器接入

- [x] 在 Sources/StudioModel.swift 接入异步扫描、缓存和取消。Sources/StudioApp.swift 提供扫描、拖尾开关和当前时刻的预览。build.sh 编译模型代码，README.md 说明本地安装与回退。
- [x] 使用真实项目副本核对关键事件、预览坐标、保存重开、剪点和比分。先执行集成测试，再构建本机应用。

### 4. 实测

- [x] 跑开发集以及独立比赛录像，按时间一对一匹配并查看代表性原帧。对照漏检与误报，文档记录限制，核验远端哈希。
