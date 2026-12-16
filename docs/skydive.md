# Skydive、Freefall 和其他实时电脑操作方案

2026-12-16 · [仓库与固定文件](data/skydive-repositories.csv) · [检索记录](data/skydive-queries.csv) · [Freefall 安装版测试](research.md) · [EMV 时序](overlap.md)

## 先看 Freefall 和 Anil 的 open-skydive

**EMV 是独立的 Swift / AppKit 实现。** 它没有嵌入、调用或派生自 Freefall。借鉴的是语音输入、任务规划和本机执行分开计时的思路，以及可取消的提前工作。Anil 的实现有直接继承关系，[许可证](https://github.com/Anil-matcha/open-skydive/blob/e6b7af6dabd70ba81b14d096725f147a3d99dc8f/LICENSE)明确列出原作 Freefall 及后续贡献者。

| 路径 | 说话时已经在做什么 | 触发动作的条件 | 对中文低延迟的启发 |
|---|---|---|---|
| [本机 Freefall 0.2.0](https://github.com/walidboulanouar/freefall/blob/e92774592e0f7502c630040acdf3fe2df6da1872/src/freefall/server/session.py#L480-L505) | Swift 客户端采集，Python 服务接收音频、画面和界面索引 | 普通按键路径松开后才开始 STT，然后走即时指令或模型 | 对短句，转写与模型串行的成本很显著 |
| [Freefall 上游](https://github.com/walidboulanouar/freefall/blob/df37774d3d7c7da9dc87eb2af8f74bdb2ba6e594/src/freefall/server/session.py#L551-L570) | [early.py](https://github.com/walidboulanouar/freefall/blob/df37774d3d7c7da9dc87eb2af8f74bdb2ba6e594/src/freefall/audio/early.py) 在合适的短暂停顿中尝试提前转写，继续说话会放弃。偏向本地，云端需选择启用 | 普通 GUI 按键路径等松开。CLI 和实时多模态另有路径 | 可以提前做没有副作用的计算，并在后续音频到来时撤销 |
| [Anil CLI 语音流水线](https://github.com/Anil-matcha/open-skydive/blob/e6b7af6dabd70ba81b14d096725f147a3d99dc8f/src/openskydive/audio/voice.py#L74-L132) | 默认每约 1 秒转写累积音频，已有 4 个空白分隔的词后才尝试提前判定。概率至少 0.7 时可触发 intent | [任务循环](https://github.com/Anil-matcha/open-skydive/blob/e6b7af6dabd70ba81b14d096725f147a3d99dc8f/src/openskydive/brain/loop.py#L270-L284)可接收后续定稿更新 | 不含空格的一句中文，通过 split() 常常只有一项。时间间隔和分词条件都不能直接照搬 |
| [Anil 的 GUI 按键路径](https://github.com/Anil-matcha/open-skydive/blob/e6b7af6dabd70ba81b14d096725f147a3d99dc8f/src/openskydive/server/session.py#L394-L412) | 收集 PCM，收到录音结束后做语音检测及转写 | 清洗文本，处理停止，随后启动任务 | 同一仓库不同入口并不享有同一种提前规划 |
| [EMV 原生程序](../Sources/EMV/Controller.swift) | 豆包提供增量中文，AX 在本机取控件，DeepSeek 计算受限候选或前半句 | 完整定稿、同一窗口、明确目标及执行策略全部通过 | 确认前只预取、预览、规划。后续按实际窗口重新找控件 |

**Freefall 够不够快。** 在本机实际加载了安装包和上游的服务代码。原项目[基准](https://github.com/walidboulanouar/freefall/blob/df37774d3d7c7da9dc87eb2af8f74bdb2ba6e594/scripts/bench_speed.py)下，安装版滚动确认 P50 为 873 ms，点击确认 2452 ms。这里有脚本注入的 STT、模型和客户端耗时。另一次单独接入真实 DeepSeek 的对照，8/8 成功，首内容 P50 为 890.5 ms。扣除断句后到模拟客户端首个动作确认的 P50 为 969.5 ms。转写和风控是零耗时替身，客户端模拟 20 ms。单独跑端点检测还要看约 520–540 ms 的典型等待。**这些数据不支持把普通 Freefall 路径当成稳定的半秒口令系统。** 各组起点不同，不能叠加中位数或直接按 EMV 的数字计算倍速。实时多模态路径未同条件联调。[原始对照与限制](research.md) · [专门讨论提前转写的提案](https://github.com/walidboulanouar/freefall/issues/959) · [否定语义讨论](https://github.com/walidboulanouar/freefall/issues/1017)

## Skydive 可以确认到什么程度

[官方说明](https://openai.com/index/meet-skydive/)介绍了持续桌面视频与流式音频，模型可以在听前半句时就处理桌面信息。其速度比较里的 17 倍、26 倍以**看到新信息到点击**为核心，不能反推“普通话说完到第一击”的 P50。EMV 现阶段输入是增量文本和 macOS 辅助功能控件，不进行实时视频理解。网页没有暴露可访问性控件或目标只是一块画布时，能力有明确差距。

| 公开研究 | 有用线索 | EMV 采用的做法 |
|---|---|---|
| [leezhuuuuu / Skydive-Research](https://github.com/leezhuuuuu/Skydive-Research/blob/3bf7737aed07f5311fb63a82eecd0b18ce322088/docs/02-architecture/model-and-inference.md) | 模型配置、流式短动作语法与推理遥测。[媒体章节](https://github.com/leezhuuuuu/Skydive-Research/blob/3bf7737aed07f5311fb63a82eecd0b18ce322088/docs/02-architecture/media-and-transport.md)讨论媒体和控制信息分开传输 | 短编号选择，指针展示和系统动作独立计时，记录提前请求和定稿后剩余等待 |
| [gxcsoccer / skydive-re](https://github.com/gxcsoccer/skydive-re/blob/de8771fb8e5ad0bb00a9ac6d10294cc1191bdba5/SKYDIVE-REPORT.md) | WebRTC 会话、本地输入、独立指针、焦点保护。要区分 Skydive 会话和通用电脑操作工具 | 当前控件标识和窗口都必须有效。原生浮层呈现目标，AX 优先，用户可立即接管 |
| [ClementineY / inside-skydive](https://github.com/ClementineY/inside-skydive/blob/901ad54aff1953bc4c314eccd126003457d1c4b2/research/03-execution-and-review/01-command-dispatch-and-recovery.md) | 命令开始、增量、就绪、取消和恢复状态分开。仓库内的简化验证能检验思路 | 明确区分已计算、可提交、已下发、目标收到和界面更新。输出半截编号、旧任务的迟到结果都不能触发动作 |
| [aezizhu](https://github.com/aezizhu/skydive-reverse-engineering/blob/d870b52e50976a9e073eae93f80d83fefcc98086/docs/ANALYSIS.md)、[divyanshsinghtomar-ds](https://github.com/divyanshsinghtomar-ds/skydive-teardown/blob/7dd0819aec04c229e8f622b35593a7f1d7b61683/SKYDIVE-TEARDOWN.md) | 客户端采集与执行分工，实时媒体与编码成本 | 常驻轻量原生路径。能在说话时取到的本机结构不放在说完后重新获取 |
| [anoop22](https://github.com/anoop22/mac-voice-agent-research/blob/7a7fab086cf8ba0b40deea51a560bf61d475bdcf/REPORT.md)、[LdwS123](https://github.com/LdwS123/skydive-review/blob/cbfe0be28d2662fcb52c5e7e2f2a94dd923f63e4/index.html) | 本地听写、语音助手与交互体验 | 按键松开提供明确提交点，自动断句另测误触风险 |

这些是对公开文档、客户端行为和项目源码的研究。具体模型架构、云端是否复用 KV、音频如何分配计算资源、内部如何并行预测都没有得到独立证实。EMV 不需要访问任何非公开服务。

### 技术博客和论文

- [OpenAI 低延迟语音基础设施](https://openai.com/index/delivering-low-latency-voice-ai-at-scale/)有助于理解媒体链路、会话和连接复用。不能据此认定 Skydive 的具体实现。
- [开发者社区实测](https://developer.aliyun.com/article/1799841)补充多步操作体验。[连续视频与轮询](https://fanweibin.cn/posts/2026-12-15-openai-skydive-continuous-video-computer-use)和[流式控制工程分析](https://www.amlethal.com/courses/skydive-realtime-computer-use/)讨论输入新鲜度、坐标和接管。演示任务时长不等于单个请求延迟。
- [Hiding Tool Latency](https://arxiv.org/abs/2610.07641)和[Heartbeat Thinking](https://arxiv.org/abs/2610.26233)讨论边听边准备推理和工具。EMV 只提前进行没有外部副作用的工作。读控件、建连和拟定动作可以作废，已经发出的点击未必能撤销。
- [Endpoint Anticipation](https://arxiv.org/abs/2606.13450)和[LiveKit 轮次调节](https://docs.livekit.io/agents/logic/turns/tuning/)提供另一条思路。可以预估说话何时结束来决定什么时候开始计算。是否允许执行还要结合显式松键、定稿和续说证据。

## 值得复用的工程细节

| 项目 | 核对的机制 | 选择 |
|---|---|---|
| [Nexting 的端点实验](https://github.com/Nexting-ai/open-skydive-bench/blob/465705bb2d38bec4db9cf9b75c4a9852081ae0f9/Product/latency/README.md#L40-L56) | 120 ms 分句等待下，短口令击中目标的时间很短。220、300 ms 改口间隔各 2 次都先点了旧目标 | EMV 单独加入两段式反例。短阈值只做计算提示，连续模式的新防护由末个有声帧计时 |
| [MiG-NJU / MiniSkydive](https://github.com/MiG-NJU/MiniSkydive/blob/a7bff27730f42e62d6b389765ce9aff80cf81bc5/src/skydive_agent/config.py#L80-L131) | 300 ms 后允许局部识别，每 250 ms 一次。3 个字、最多 5 次是其早期动作配置 | 保留增量输入，避免把汉字数量直接当作意图完整性。每句最多预请求 2 次 |
| [Qian-456 / xianyin-browser](https://github.com/Qian-456/xianyin-browser/blob/254c278b218531a1f98b5e495283ddf9c801e3fa/plan_overlap.py) | 目标、修订号与当前任务范围绑定，只有匹配的候选可以一次性消费 | 绑定语音轮次和当前窗口。切换窗口或任务立即取消 |
| [nafisfaysal / OpenSkydive](https://github.com/nafisfaysal/OpenSkydive/blob/3fdacc372ddf80f18f7cb0e863e9c843c08784a5/Sources/OpenSkydive/DisplaySession.swift#L58-L75) | 可以不生成 JPEG，仅预取当前界面标签，检查活动进程 | 在语音到来时预取 AX。屏幕录制不进入 EMV 的必要权限 |
| [romanyrefaat1 / skydive-locally](https://github.com/romanyrefaat1/skydive-locally/blob/2ee97a6843d575f86b14a3f3d9bf6f1f293b7968/core/src/voice.rs)、[skydive-ds](https://github.com/zzm1234560621-prog/skydive-ds/blob/ca4fe6e6642f064a6d6b74b7f8c05c0913564d09/skydive_ds/voice.py) | 前者有 1.5 秒、3 个词的预取条件和只读预测路径，后者一个增量路径间隔约 0.55 秒 | 口令常常只有一两秒。按可验证的控制词和当前屏幕候选触发优于固定长周期等待 |
| [OpenSky 计时说明](https://github.com/saadkamal/opensky/blob/5bace4ef359b3053426c58c8bf9392be1a407154/docs/fast-voice.md) | 简短滚动用本地转写和已知应用，作者报告音尾到首个变化像素 P50 266 ms | 直接点名和滚动由原生规则处理。派发、接收和实际屏幕变化须分列。沿用此文档的项目不算第二份测量 |
| [SKFIY-NEXT](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/Input.swift#L377-L424) | 特定鼠标分支会等待约 15、28 或额外约 100 ms，覆盖 Chromium 等情况 | 保留前后检查。在可访问的按钮上优先调用 AXPress，不为每条指令启动外部工具，执行不等待动画 |
| [AidenNovak](https://github.com/AidenNovak/open-skydive/blob/47e20377c157c41274b008cc0e6780ea287a2557/docs/architecture.md)、[shubs-d](https://github.com/shubs-d/Freefall/blob/c1e3b85792aefb97e6f1c88b254970cd2ef5eac4/crates/voice/src/speculate.rs)、[weishuyue](https://github.com/weishuyue/SkydiveKit/blob/e93ccad4cb075c71ad7a0aa1f2c4c99ac020a7fd/desktop/app/speech.js) | 配置方案、受限局部推理、本地语音提前转写 | 架构提案、真实源码和独立测量分别标注，模型归属和口头速度不能视为基准 |
| [NanoSkydive](https://github.com/TianyuCodings/NanoSkydive/blob/2b945f06a3acd4b567d4beb5f7590cbd526807ac/README.md)、[Steelman-Labs](https://github.com/Steelman-Labs/open-skydive/blob/660e0267ccf84dd40d5208814741a3cfa6671be8/README.md)、[Nexting](https://github.com/Nexting-ai/open-skydive/blob/b681aa6f6fa6403d4668646a8b72bec754c46894/docs/ARCHITECTURE.zh-CN.md) | 视觉落点、多模态操作和持续执行 | 若未来加入视觉路径，应在无法命中 AX 时才按需触发，并单列视觉延迟与权限 |

## 索引覆盖范围

27 组 GitHub 关键词检索和 1 组文档引用补充，涉及 Skydive、SkyDev、open-skydive、Freefall、reverse engineering、语音、延迟等。返回 2399 条含重复命中，按项目去重后 996 个候选。两次查询的返回数比搜索报告数各少 1，检索期间仓库也有变化。不能保证覆盖私有、已删除、未收录或未使用这些关键词的仓库。

本机取得 943 个项目的文本或代码快照。按名称、说明、关键词和人工检查去除明显无关项后，索引保留 **845 条**。其中 5 个浅克隆、828 个选取文件的文本快照、12 个仅有元数据。后者包括空仓库、只有许可证或压缩包的条目。没有把不明安装包作为程序运行。

- 重点核读 18 个，补充核读 19 个。其余为 495 条实现线索、79 条配套与实验、222 条引用或目录、12 条仅元数据。核读指审阅关键文件和相关路径，不能理解为逐行审核整个仓库。
- 索引所涉本地样本含 21276 份源码和 6721 份文档。按相关性优先取根文档、设计、语音、会话、计划和执行等文件，常规上限为 8、70 或 450 份，每份不超过 800000 字节。词项只是导航信号，命中“预推理”不代表主路径已启用或得到独立验证。
- GitHub 标为 fork 的有 171 条，131 条与更早列出的某一项目的首篇文档文本相同。两种重复信号可能重叠。首篇文档相同不能推出代码相同。CSV 记录固定版本、定位文件、检索式编号和重复关系，方便复查。保留检索时星数，不作为效果评分。
