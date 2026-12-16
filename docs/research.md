# EMV 技术调研与复现实验

> 早期实验记录，保留当时的版本和计时方式。最新结果见[边听边推理与真实点击](overlap.md)、[模型对照](models.md)和[权限说明](permissions.md)。

2026-12-16 · Apple M5 Pro · Darwin 25.6.0 · Apple Swift 6.3.3

## 结论

对于“向下滚动”“点击增加”这类指令，缩短句尾等待、在用户说话时预先找好控件，比再串一个意图模型更有价值。复杂意图保留 DeepSeek。EMV 使用可见的虚拟指针，实际动作和动画并行。真实系统光标仍由人控制。

需要区分三个问题。第一，说完话后多久开始操作。第二，屏幕突然变化时多久能反应。第三，多个动作之间间隔多久。本文对第一个问题做了回放实验，测量了第三个问题的一部分，没有对第二个问题宣称与 Skydive 持平。

## Skydive 的速度从哪里来

[OpenAI 官方说明](https://openai.com/zh-Hans-CN/index/meet-skydive/)明确描述了两路持续输入。整张桌面的视频持续更新，语音直接以音频 token 进入模型。执行动作时仍能观察变化，用户没说完就能开始处理前半句。官方 17 倍和 26 倍比较的是模型看到新信息再点击的反应速度，基准为同一 GPT-6.1 Terra 的旧电脑操作链路。它不能换算成“从一句话结束到首击多少毫秒”。

[Christian Sparks 的拆解摘要](https://www.whatpeoplemade.com/i/astra-reverse-engineered-skydive-s-inner-workings-176169.html)提到 WebRTC 传输和自定义电脑操作事件，并推测代理循环主要在远端。客户端承担采集、会话维护和执行的分工与官方描述相符。协议细节和云端推理调度未获官方证实。[APIYI 的复刻分析](https://help.apiyi.com/en/skydive-open-source-reverse-engineering-30-minutes-1-fps-en.html)及[量子位的报道](https://eu.36kr.com/zh/p/4114212328785665)把开源项目拆为命令路由、推理和本地执行。二手报道中的帧率、开发耗时与演示成绩仅作线索。本次没有访问专有服务的内部接口，也没有对闭源客户端进行抓包。

EMV 的输入是豆包流式文本和 macOS 辅助功能控件。它能够先指向、边说边预取、快速执行明确命令。对任意画布、动态视频和没有暴露可访问性的元素，目前缺少持续视觉理解。这个差异直接限制能完成的任务类型。

## 本机的 Freefall

同名项目有多个。已安装版本为 `ai.freefall.app` 0.2.0，内置 Python 3.13.18，资源清单对应 [e927745](https://github.com/walidboulanouar/freefall/tree/e92774592e0f7502c630040acdf3fe2df6da1872)。本次下载的上游主分支为 [df37774](https://github.com/walidboulanouar/freefall/tree/df37774d3d7c7da9dc87eb2af8f74bdb2ba6e594)。所有脚本均从后者取，两次运行分别加载安装包与检出源码的 brain。未改动 Freefall 的配置、账号或安装内容。

- **普通模式**。Swift 客户端发送变化的画面、控件索引和 PCM 到本机 WebSocket。安装版 [session.py](https://github.com/walidboulanouar/freefall/blob/e92774592e0f7502c630040acdf3fe2df6da1872/src/freefall/server/session.py#L480-L505) 接到结束事件后启动转写。英文即时指令先走 [instant.py](https://github.com/walidboulanouar/freefall/blob/e92774592e0f7502c630040acdf3fe2df6da1872/src/freefall/instant.py)，其他请求进入计划器。计划器逐行解析并发起风险检查，Swift 端接收并执行。控件允许时用 AXPress，有些动作仍需键鼠事件。
- **新版优化**。[提前转写](https://github.com/walidboulanouar/freefall/blob/df37774d3d7c7da9dc87eb2af8f74bdb2ba6e594/src/freefall/audio/early.py) 默认针对本机语音服务，在静音期间试算，后面又说话就丢弃。云转写需显式开启，可能重复计费。新版把目标反馈提前到风险判定前，让用户更早知道落点。
- **实时模式**。[Live 预览](https://github.com/walidboulanouar/freefall/tree/df37774d3d7c7da9dc87eb2af8f74bdb2ba6e594#live-mode-preview) 使用常驻实时多模态会话和工具调用，先尝试可访问性定位。它和普通模式的 planner 有不同的延迟分布。没有用其他付费实时模型测试 Live，不能把以下数字套到它上面。
- **指针**。安装版 [ClientSession.swift](https://github.com/walidboulanouar/freefall/blob/e92774592e0f7502c630040acdf3fe2df6da1872/app/Sources/FreefallClient/ClientSession.swift#L975) 已经并行启动指针飞行和执行。旧版本曾出现的等待动画问题不能直接套到本机。

### 固定模型耗时的对照

使用 [bench_speed.py](https://github.com/walidboulanouar/freefall/blob/df37774d3d7c7da9dc87eb2af8f74bdb2ba6e594/scripts/bench_speed.py) 回放合成 WAV。每场景 30 次，seed 1。服务端真实运行，客户端是模拟的 FixtureApp。语音识别 300 ms，模型首 token 1,200 ms，两者加 ±15% 抖动，决策 400 ms，客户端执行 20 ms。时钟从最后有声音频块算起。下表为原脚本按线性插值计算、四舍五入显示的 P50 / P95，单位 ms。[逐次记录](data/freefall.csv) · [官方计时口径](https://github.com/walidboulanouar/freefall/blob/df37774d3d7c7da9dc87eb2af8f74bdb2ba6e594/BENCHMARKS.md)

| 场景 | 安装版首次动作确认 | 上游首次动作确认 | 安装版成功 | 上游成功 |
|---|---:|---:|---:|---:|
| 滚动 | 873 / 908 | 874 / 910 | 30/30 | 30/30 |
| 搜索 | 2053 / 2251 | 2054 / 2250 | 30/30 | 30/30 |
| 点击 | 2452 / 2632 | 2448 / 2634 | 30/30 | 30/30 |
| 打开查找栏 | 无有效动作 | 2084 / 2224 | 0/30 | 30/30 |
| 回答问题，计首个文字回答 | 2107 / 2196 | 2108 / 2199 | 30/30 | 30/30 |

点击的目标提示 P50 从 2431 到 2025，提前 406 ms。动作确认仅差 4 ms。查找测试用的是非浏览器 FixtureApp。安装版将该指令识别为打开应用，未达到脚本预期。新版对浏览器快捷键加了应用判断，这个 fixture 转入模拟计划器。失败计入总数，不能据此断言真实 Chrome 中的查找失败。

另跑 150 次对照，将 STT、TTFT、决策都设为零，按键等待设为零，保留 20 ms 客户端执行。脚本在每个 40 ms 块的开始时发整块，最后一块相对标记的语音末尾可能提前 20–40 ms。因此逐条减去实际 endpoint 时间再统计，安装版滚动约 23 ms、搜索和点击各约 46 ms。这个数字包含模拟客户端。它提示优化优先级应放在检测句末与模型等待上，不能据此宣称把 Python 换成 Swift 能省掉两秒。

[断句测试](data/endpoints.csv) 每版 9 种录音，每种 30 次。普通样本约 520–540 ms。尾部咳嗽约 1780 ms。带风扇声的样本在安装版 30 次均未在 3 秒内结束，上游约 820 ms。越激进的自动断句越容易把思考中的停顿误当成结尾。

### 同一百炼模型的实网小样本

两边都用 `deepseek-v4.1-flash-1214` 和同一工作空间，关闭深度思考。任务是从一个同名输入框和一个按钮中选中 Search 按钮。只有测试界面被序列化。[逐次结果](data/planner.csv)

| 测试 | 成功 | 统计终点 | P50 | 范围 |
|---|---:|---|---:|---:|
| 安装版 Freefall 规划器 | 8/8 | 真实模型第一段文字 | 890.5 ms | 648–1495 ms |
| 安装版 Freefall 整条测试链路 | 8/8 | 客户端收到首动作确认，减 endpoint | 969.5 ms | 760–1617 ms |
| EMV 测试构建 | 8/8 | 收到并解析出有效动作 | 448.5 ms | 366–578 ms |
| EMV 1e9a68b | 8/8 | 收到并解析出有效动作 | 485.5 ms | 444–639 ms |

Freefall 在原脚本进程内替换了模拟模型的 stream 实现，改用自带 OpenAICompatibleProvider，保留原提示词、1 张模拟图、原语音与安全模块的零耗时替身、20 ms 的模拟客户端。两组各 4 次。EMV 用 VoiceCore 网络代码强制走模型，输入仅有两个控件名称和角色。没有比较相同图像 token 数，也没计入 EMV 的跨应用响应或人工确认。两种测试都有网络波动，适合选择技术路线，不适合计算产品级加速倍数。

## 其他实现与取舍

[SKFIY-NEXT](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/Input.swift#L377-L424) 的鼠标注入分支会在移动后等 15 ms，普通按下到抬起约 28 ms，Chromium 路径另有约 100 ms 的特殊处理。这些是特定分支的代码常数。没有把它们视为 SKFIY 整机实测。其 [VerifiedActions](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/VerifiedActions.swift) 的前后观察很适合高后果、跨应用的长任务。

[Opensky 的工程记录](https://github.com/saadkamal/opensky/blob/4d1134a707cfb58913e01b61e294874b841503a1/docs/fast-voice.md) 用静音时段提前做本地转写，报告滚动的首个变化像素中位数 266 ms。它测的是屏幕结果，口径比本项目的派发更严格。[另一个同名 Freefall](https://github.com/kendrekaran/freefall/blob/d506f206873ad390bfb78c22d3b0ee05476c420f/docs/ARCHITECTURE.md) 的纯 Swift 版也做逐行解析，并在动作后重新观察。两者都说明简单命令值得在本地直达。

EMV 将观察移到说话期间，用 [AXUIElementCopyMultipleAttributeValues](https://developer.apple.com/documentation/applicationservices/1462051-axuielementcopymultipleattribute) 批量取控件属性，执行前复核进程、窗口、名称与位置。优先 [AXUIElementPerformAction](https://developer.apple.com/documentation/applicationservices/1462091-axuielementperformaction)，不等待指针动画结束。若已有 AXPress 但调用超时，就停止并提示，避免双击。确实没有按压动作时才尝试命中校验和按进程投递事件。

[豆包新版接口](https://docs.volcengine.com/docs/doubao-voice/real-time-speech-recognition?lang=zh) 可用 16 kHz 单声道 PCM，partial 每次是可修订的完整临时文本。EMV 仅在 completed 后执行。固定术语不包含用户窗口文字。按住说话松开时追加 3 个 80 ms 静音块帮助收尾，连续模式使用服务端 VAD。追加数据会增加少量处理时长。百炼接入遵循 [工作空间地址](https://help.aliyun.com/zh/model-studio/base-url) 和 [DeepSeek 参数](https://help.aliyun.com/zh/model-studio/deepseek-api)。模型只返回一条动作和可选继续标志，每步都绑定本次控件表。复杂请求最多五步，重新观察后再问。稳定临时稿可提前推理一次，默认关闭以控制费用与文本外发。

## 实际可达到的体验

简单命令适合频繁操作，按住说话能省去句尾检测。语义定位在网络状况好时通常可在约一秒内给出反馈，远端点击默认仍需人工确认。0.3.1 可单独放行少数只读导航名称，[从语音结束到点击的实测](native.md)单独注明了确认边界。连续看画面、在变化出现的一瞬间做反应，受制于当前感知与模型接口，尚无证据达到 Skydive 的速度或泛化水平。
