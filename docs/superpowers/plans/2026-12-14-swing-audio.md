# 本地挥拍与声音分类实施计划

**目标** 在关键事件里复核左右挥拍和击球声、落台声。Astra 仅用于开发标注，运行时不联网，沿用本机 Vision、Swift 和 AVFoundation。
**约束** 开发期获准使用整片，先用 1547 原片 68.5 至 74.5 秒。新证据独立保存，不改剪点、比分或原始峰值。

- [x] Sources/SwingDetector.swift 读取主桌两端姿态，以腕肘相对躯干运动识别挥拍。用无声、缺姿态、左右挥拍和真实片段验证。
- [x] Sources/ContactAudio.swift 分析本地音频的瞬态与频谱，输出声音候选。噪声和弱证据允许未知，无音轨返回空结果。用真实波形和合成信号验证。
- [x] 在 Sources/ContactReview.swift 组合运动、球路与声音，保留冲突和未知状态。接入 StudioModel、StudioApp、RallySequenceView 和 build.sh。
- [x] 测试新旧项目、取消、复核、跨段隔离、无声和已确认比分。与独立原片观察相对照，报告不确定性，构建验证后提交和推送。
