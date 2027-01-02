# 剪辑池的副本、精剪和慢放

- 在 Tests/MontageEditingSmoke.swift 验证旧剪辑池、重复复制、短片、半速时长、拆分和保存恢复。
- 在 Sources/StudioModel.swift 分开成片片段和回合的 ID。预览和导出共用同一份剪点与倍速映射。只修改项目的剪辑池字段。
- 在 Sources/StudioApp.swift 以成片顺序和胶片为主界面。双击片段精剪，点变速切换右栏，一键生成末尾三秒半速副本。试播原片段及副本后停下。
- 用副本操作 Mac 界面并导出，检查顺序、读到末尾、时长、原回合及记分牌数据。核对签名、压缩包及 GitHub 提交。
