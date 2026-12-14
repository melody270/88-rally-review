# TT3D 单目乒乓球三维重建调研

2026-12-14 核对了 Gossard、Ziegler、Zell 的 [CVPR Workshops 2025 论文](https://openaccess.thecvf.com/content/CVPR2025W/CVSPORTS/papers/Gossard_TT3D_Table_Tennis_3D_Reconstruction_CVPRW_2025_paper.pdf)、[作者项目页](https://cogsys-tuebingen.github.io/tt3d/)和[官方仓库 f079b79](https://github.com/cogsys-tuebingen/tt3d/tree/f079b7918f94db42956367c806b2f1ae25b7150e)。

**TT3D 已开源。建议 88 复盘台先在已切好的固定机位回合上试验落台定位和单板三维球路。** 论文从一段回合内的二维球迹出发，评测的是单板轨迹重建。现有证据无法证明它能改善整场视频的回合切分，也无法给出可靠的转速精度。[论文 §4](https://openaccess.thecvf.com/content/CVPR2025W/CVSPORTS/papers/Gossard_TT3D_Table_Tennis_3D_Reconstruction_CVPRW_2025_paper.pdf#page=5) · [论文 §7](https://openaccess.thecvf.com/content/CVPR2025W/CVSPORTS/papers/Gossard_TT3D_Table_Tennis_3D_Reconstruction_CVPRW_2025_paper.pdf#page=8)

## 开放范围

| 资源 | 核验结果 |
| --- | --- |
| TT3D | [代码许可为 MIT](https://github.com/cogsys-tuebingen/tt3d/blob/f079b7918f94db42956367c806b2f1ae25b7150e/LICENSE)，复制或分发实质部分应保留版权及许可声明。仓库包含[台面分割权重](https://github.com/cogsys-tuebingen/tt3d/tree/f079b7918f94db42956367c806b2f1ae25b7150e/weights)，约 68.5 MB。[Python 依赖](https://github.com/cogsys-tuebingen/tt3d/blob/f079b7918f94db42956367c806b2f1ae25b7150e/requirements.txt)包括 PyTorch、OpenCV、SciPy 和 CasADi。 |
| 二维球检测 | [TT3D README](https://github.com/cogsys-tuebingen/tt3d#setup) 中 BlurBall 尚未发布的说明已过时。作者已发布 [BlurBall 代码](https://github.com/cogsys-tuebingen/blurball)、[MIT 许可](https://github.com/cogsys-tuebingen/blurball/blob/main/LICENSE.md)和[独立的权重下载入口](https://cloud.cs.uni-tuebingen.de/index.php/s/6Z8TpM3sXRKHzGC)。[权重再分发问题](https://github.com/cogsys-tuebingen/blurball/issues/2)仍未得到明确答复，发布应用前应另行确认。 |
| 数据 | [评测包](https://github.com/cogsys-tuebingen/tt3d/tree/f079b7918f94db42956367c806b2f1ae25b7150e/data/evaluation)含真值、合成观测和相机参数。[项目页](https://cogsys-tuebingen.github.io/tt3d/)另列出[侧面与斜侧面原视频](https://cloud.cs.uni-tuebingen.de/index.php/s/SCKq85JZEmKoC6J)。项目页标注的 CC BY-SA 4.0 适用于网站，外部数据的再分发许可需单独核实。 |

## 从像素到三维球路

1. **相机标定。** U-Net++ 分割台面，拟合边线确定四角，结合球台几何用 PnP 和焦距优化求相机参数，再用卡尔曼滤波平滑结果。论文报告的 mIoU 0.92 和 70 帧/秒只衡量分割模型。[论文 §3](https://openaccess.thecvf.com/content/CVPR2025W/CVSPORTS/papers/Gossard_TT3D_Table_Tennis_3D_Reconstruction_CVPRW_2025_paper.pdf#page=4) · [标定流程](https://github.com/cogsys-tuebingen/tt3d#camera-calibration)
2. **定位落台时刻。** 对球心的两个像素坐标分别拟合分段二次曲线，以运动模糊方向辅助选分段点。相邻曲线的交点给出帧间落台时刻与位置。再将像素射线与高出台面一个球半径的平面相交，得到落台时球心的三维位置。[论文 §4](https://openaccess.thecvf.com/content/CVPR2025W/CVSPORTS/papers/Gossard_TT3D_Table_Tennis_3D_Reconstruction_CVPRW_2025_paper.pdf#page=5)
3. **拟合飞行和反弹。** 固定落台位置与时间，优化落台前速度和角速度共六个分量。飞行模型包含重力、空气阻力和马格努斯力，反弹考虑摩擦。CasADi/IPOPT 使预测轨迹投回画面后尽量贴合检测点。人体姿态另用 RTMPose、MotionBERT 和脚部接地约束估计，求解球路可独立进行。[物理模型](https://openaccess.thecvf.com/content/CVPR2025W/CVSPORTS/papers/Gossard_TT3D_Table_Tennis_3D_Reconstruction_CVPRW_2025_paper.pdf#page=6) · [优化与人体姿态](https://openaccess.thecvf.com/content/CVPR2025W/CVSPORTS/papers/Gossard_TT3D_Table_Tennis_3D_Reconstruction_CVPRW_2025_paper.pdf#page=7)

## 论文精度及适用条件

[论文 §7.1–7.2 及表 1](https://openaccess.thecvf.com/content/CVPR2025W/CVSPORTS/papers/Gossard_TT3D_Table_Tennis_3D_Reconstruction_CVPRW_2025_paper.pdf#page=8)分别评测了两个环节。台角检测在训练集以外的 40 张图上误差为 2.39 ± 1.47 像素。球路实验用多机位系统以 200 Hz 采集两名俱乐部选手的三维球迹。由于当时的 BlurBall 未针对采集用的橙色球训练，作者将真值投影成 25 fps 的二维观测。加噪组对球心位置、模糊方向和长度分别施加标准差为 2 像素、6° 和 1 像素的噪声。[评测输入](https://github.com/cogsys-tuebingen/tt3d/tree/f079b7918f94db42956367c806b2f1ae25b7150e/data/evaluation)已具备相机参数和单板观测，未覆盖原视频检测的全部误差。

| 视角 | 无噪声成功率 | 无噪声三维 MAE | 加噪成功率 | 加噪三维 MAE |
| --- | ---: | ---: | ---: | ---: |
| 侧面 | 97.3% | 8.9 cm | 97.3% | 12.4 cm |
| 斜侧面 | 91.5% | 14.5 cm | 89.9% | 17.1 cm |
| 背面 | 92.3% | 22.3 cm | 86.9% | 29.8 cm |

- [官方评测脚本](https://github.com/cogsys-tuebingen/tt3d/blob/f079b7918f94db42956367c806b2f1ae25b7150e/tt3d/rally/benchmark.py)先求每条轨迹逐点三维欧氏距离的均值，再对成功轨迹取平均。分段或落台求解失败、长度不符、均值超过 1 米均计失败。**8.9 cm 是成功轨迹的平均空间误差，不能当作落点误差。** [项目页](https://cogsys-tuebingen.github.io/tt3d/)写 130 条，[当前数据目录](https://github.com/cogsys-tuebingen/tt3d/tree/f079b7918f94db42956367c806b2f1ae25b7150e/data/evaluation/3D_gt)和各视角各有 139 个 CSV，复现时应注明样本数与版本。
- [论文 §7.2–7.3](https://openaccess.thecvf.com/content/CVPR2025W/CVSPORTS/papers/Gossard_TT3D_Table_Tennis_3D_Reconstruction_CVPRW_2025_paper.pdf#page=8)说明缺少旋转真值。相机移动会影响曲线分段，低机位和遮挡会干扰标定。落台后至少要看到三帧球，抢上升期和近身遮挡尤其容易失败。

## 官方示例用于真实视频时的注意事项

- [回合入口](https://github.com/cogsys-tuebingen/tt3d/blob/f079b7918f94db42956367c806b2f1ae25b7150e/tt3d/rally/rally.py)读取静态 `camera.yaml` 与 `ball_traj_2D.csv`，后者需提供 [Frame、Visibility、X、Y、L、Theta](https://github.com/cogsys-tuebingen/tt3d/blob/f079b7918f94db42956367c806b2f1ae25b7150e/tt3d/traj_seg/utils.py)。脚本假定发球可见，忽略前三条观测，固定 25 fps，导出 `idx,x,y,z` 时帧号转为 `uint8`，超过 255 会回绕。应保留原片时间戳、去重帧映射和足够宽的帧号类型。
- [分类函数](https://github.com/cogsys-tuebingen/tt3d/blob/f079b7918f94db42956367c806b2f1ae25b7150e/tt3d/traj_seg/segmenter.py)按画面水平速度是否变号区分击球和落台。背视时球台纵向可能接近画面竖直方向，需要独立验证该规则。另一个差异是评测脚本显式补偿 2 cm 球半径，回合入口沿用[几何函数默认的零偏移](https://github.com/cogsys-tuebingen/tt3d/blob/f079b7918f94db42956367c806b2f1ae25b7150e/tt3d/rally/geometry.py)，比较结果前应统一球心高度。

## 88 复盘台的实测

在 Apple 芯片 Mac 上测试了两个独立问题。第一个实验用原视频检查落台时刻，第二个实验用作者的二维观测检查三维求解。没有在本地比赛录像上验证三维真值。

### 原视频里能找到多少次落台

本次使用同一段固定机位录像的 9 个片段，共 1,560 帧，约 52 秒，1920 × 1080，29.97 fps。采用同一组人工近似台角，复用开发集的 AI 参考标注和忽略区间。按时间顺序一对一匹配，容差 ±2 帧（约 67 ms），65 个参考事件参与计分。结果只描述该开发集上的事件匹配，未评估整场回合切分、比分或落点米制误差。

| 输入和处理方法 | 命中 | 误报 | 漏检 | 忽略候选 | 精确率 | 召回率 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| A · 原视频 → 88 现有时间轴直接检测 | 6 | 0 | 59 | 1 | 100% | 9.2% |
| B · 原视频 → Core ML BlurBall 选球 → 88 落台规则 | 42 | 0 | 23 | 2 | 100% | 64.6% |
| C · 原视频 → 同一批球心 → Swift TT3D 二维分段及台面过滤 | 54 | 6 | 11 | 7 | 90.0% | 83.1% |

**先解决找球问题，再判断轨迹转折。** A 到 B 同时换了球检测和轨迹关联，且 B 绕开了部分时间轴处理，不能将 36 次新增命中全部归因于模型。B 和 C 共命中 35 次，B 独有 7 次，C 独有 19 次。保留两路证据有价值。按参考事件求并集得到的 61 次仅供诊断，真正融合时还要解决重复、冲突和误报。

- 收紧到 ±1 帧，B 命中 41 次、误报 1 次，C 命中 48 次、误报 12 次。C 在 ±2 帧下命中的 54 次中，53 次具有粗略参考位置，像素距离中位数 14.5 px，P95 为 135.2 px。此时不能承诺擦边、压线或精确落点判断。
- 例子：按各片段起始秒数标识，1980 秒片段有 11 个参考，A/B/C 分别命中 0/10/10 次。2940 秒片段有 6 个参考，B 命中 2 次，C 全部命中并多报 3 次，其中 1 次紧邻参考击球。需要保留回看原帧和排除候选的能力。
- 另一组固定输入对照使用实验室已选好的 Python 球心缓存。88 规则命中 37 次、误报 0 次，Swift TT3D 命中 51 次、误报 4 次。原生视频流程重新做了解码、模型推理和目标选择，两组数字应分开报告。

#### 复核路径

- A 取当前分支 `9eb6af4` 的 [PointDetector.scanTimelineEvents](../Sources/PointDetector.swift#L2330)，对完整测试片逐段调用，取未被排除的直接 `.bounce`。未计入 [RallyReconstruction](../Sources/RallyReconstruction.swift) 推断的事件。该结果不代表其他分支或整套回合识别的召回率。
- B、C 使用相邻工作区的 `tabletennis/ball-track-lab`，这些实验文件不在本仓库中。编译 `models/BlurBallFP16.mlpackage` 和 `ios/BlurBallLab/Checks/LandingVideoCheck.swift`，以球台短边为第 1、3 边，运行原片生成 `video.landings.json`。B 将其中 `track` 的非空球心和原始时间转成 `BallSample`，间隔超过 105 ms 断开，调用 [timelineEvents(in:table:)](../Sources/PointDetector.swift#L2449)，同侧 120 ms 内去重。C 直接读取 `events`。实验室的 Swift 实现只使用 XY，分段惩罚为 200，窗口上限为 2 秒和 120 个观测，间隔超过 180 ms 断开。B、C 的差异还包括缺帧策略和台面过滤。
- 参考文件为 `fixtures/ai-events-expanded-v1.json`，SHA-256 前 12 位为 `36a9b4657255`。评分调用 `src/evaluate_tt3d.py` 的 `prepare_reference` 和 `score_candidates`。缓存对照由 `src/benchmark_tt3d_swift.py` 生成。实验室 `VideoAnalysis.swift`、`LandingAnalysis.swift`、`TT3DSegmentation.swift` 的 SHA-256 前 12 位分别为 `b1e6f5cdbc01`、`a5b4c1f900c4`、`cfa0232c5383`。

### 有了球心和相机参数，三维解算有多准

在本机调用作者的分段、交点、射线求交、CasADi/IPOPT 和轨迹重建函数，逐个处理 [官方评测包](https://github.com/cogsys-tuebingen/tt3d/tree/f079b7918f94db42956367c806b2f1ae25b7150e/data/evaluation) 的 `side`、`oblique`、`back` 三组加噪 CSV。同一批球路投影到三个视角，每组 139 条，共 417 组观测。三维真值只在最后评分时使用。

| 视角 | 满足评测条件 | 成功轨迹平均空间误差 | 逐条平均误差的中位数 |
| --- | ---: | ---: | ---: |
| 侧面 | 136/139（97.8%） | 10.59 cm | 7.82 cm |
| 斜侧面 | 130/139（93.5%） | 15.28 cm | 11.35 cm |
| 背面 | 134/139（96.4%） | 25.78 cm | 20.95 cm |

**像素吻合不足以证明深度正确。** 背视的 88 条重投影均方根误差小于 3 px 的轨迹里，37 条的三维平均误差仍大于 20 cm。例如 [back/013.csv](https://github.com/cogsys-tuebingen/tt3d/blob/f079b7918f94db42956367c806b2f1ae25b7150e/data/evaluation/back/013.csv) 的两项误差分别为 1.84 px 和 60.43 cm。低重投影误差只能作为筛查项。真实视频没有三维真值，无法在线使用评测脚本的 1 米排除条件。

复测采用 Python 3.12、NumPy 1.26.4、SciPy 1.17.1、OpenCV 4.11 和 CasADi 3.7.0。用本地已有的 `a2ef524` 源码和数据，已核对 `tt3d/` 与 `data/evaluation/` 两棵 Git 树和带 MIT 许可的 `f079b79` 完全相同。按 [benchmark.py](https://github.com/cogsys-tuebingen/tt3d/blob/f079b7918f94db42956367c806b2f1ae25b7150e/tt3d/rally/benchmark.py) 的流程编写临时驱动，直接读取 CSV 和 YAML，开启模糊方向项，L=300，落台球心高 2 cm，初始速度为 (0, ±5, −1) m/s，初始角速度为零，关闭旋转正则。每条独立运行，异常记为失败后继续。共 14 条平均误差超过 1 米，2 条无法分段，背视 015 另有 1 次索引异常。求解器在部分背视样本上发出数值警告。统计沿用轨迹误差条件，未额外要求 IPOPT 声明收敛。公开数据规模、依赖版本和异常处理与论文环境未完全对齐，表中为本地复测值，无法据此判断与论文数值不同的具体原因。

## 建议的接入顺序

1. **先在选中回合里做落台复核。** 复用现有四角和球网方向，先追踪全分辨率原片中的目标球。保存真实时间戳、原片归一化坐标、候选来源和缺帧信息，缓存后可重复运行两套规则。原片方向、裁剪框和分析帧坐标需要显式转换。两路分歧进入关键事件轨，可逐帧确认、排除或恢复。保留原剪点、人工比分和无模型回退路径。
2. **先展示二维轨迹和粗落区。** 已确认的落台点可用平面单应变换映射到俯视球台。普通四角投影会忽略球半径和透视偏差，对空中球没有唯一深度。不要用它直接测过网高度。轻挡、搓球没有明显声音时仍保留视觉候选。
3. **再离线验证单板三维球路。** 首选固定、适当抬高的侧视机位。补齐相机内外参和畸变校验，使用原始时间间隔。先试落台前后都有连续球心的一板，缺失、遮挡、未落台出界、下网以及发球两跳应分别处理。拟合不可靠时仅展示可见的二维证据。姿态可后加，暂不提供确定转速、旋转类别或自动判分。
4. **用未调参的另一场比赛决定是否推广。** 按机位、帧率、遮挡和打法分层，人工逐板核对击球、落台帧和落区。对照原片与事件序列，分别统计误报、漏报、时间偏移、落区命中和无法估算占比。只有在独立整场评测中确认漏切、误切、合并与截头截尾改善，才考虑让结果自动影响剪点。三维高度和速度需要同步多机位或独立测量作参考。
