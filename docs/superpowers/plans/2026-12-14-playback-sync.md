# 球迹回放同步计划

**目标** 在正常播放、慢放、暂停和跳转时，让原片黄圈与双视图共用源视频的时间戳。只改预览，不改球心检测、剪点、比分和导出。

- [x] 用 1547 第七回合副本录制静音回放，按画面中两侧球员姿态匹配视频帧，量化黄圈与已存球心的位置差。用 Tests/BallTimingSmoke.swift 复现漏帧滞留。
- [x] Sources/BallTrail.swift 与 Sources/BallFlight.swift 统一短缺口采样策略，保留选段边界与长断轨。
- [x] Sources/StudioModel.swift、Sources/StudioApp.swift 和 Sources/BallView.swift 使用视频时间驱动预览。保留裁剪、旋转、拖动球台和定位落点。
- [x] 重跑快慢速回放、暂停与帧进、项目副本及边界回归。校验签名和包内容后提交、推送。
