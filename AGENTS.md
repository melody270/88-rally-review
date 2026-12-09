# 88 复盘台协作约定

- 后续开发按任务选用 [Superpowers](https://github.com/obra/superpowers)。排查 Bug 时查阅 `systematic-debugging`，先复现并找出根因，再改代码。漏球、误剪、比分和导出问题优先用原录像与项目副本验证。
- 涉及多个模块的需求先明确可验收的结果，再按 `writing-plans` 拆分。交付前按 `verification-before-completion` 实跑相关流程。识别改动要核对目标回合，并比对需要保留的剪点和已确认比分。
- 每完成一项需求，先验证改动，再提交该需求相关的文件（`git commit`），并立即推送到对应的 GitHub 分支（`git push`）。
- 结束任务前确认推送结果。如果提交或推送受阻，向用户说明当前状态和具体原因。
