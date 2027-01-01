# 时间轴记分栏实施计划

> **For agentic workers:** Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox syntax for tracking.

**目标** 将本球的发球、得分、原因、播放和两档精彩标记放在时间轴上方，保留原项目的所有记录。

**方案** SwiftUI 视图调用现有逐球操作。只有精彩级别增加可选字段，旧记录不用迁移。

- [x] 在 Tests/GuidedReviewSmoke.swift 用旧项目副本测试一星、两星、取消、存取和撤销，核对所有回合和记分记录。先确认旧版缺少两星能力。
- [x] 在 Sources/Media.swift 和 Sources/StudioModel.swift 增加两星标记，沿用精彩球库和撤销机制，五星评级独立保留。
- [x] 在 Sources/StudioApp.swift 调整播放器下方布局和时间轴标记，展开原因时只在点击选项后保存。
- [x] 在副本验证不同窗口宽度、发球、记分、原因、播放和星标。按 ID 比对剪点、记分时间和原因。
- [x] 更新 Info.plist，验证签名与压缩包，提交并核对远端版本。
