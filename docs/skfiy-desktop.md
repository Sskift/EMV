# SKFIY-NEXT 如何读取桌面，EMV 哪一步值得提前做

2026-12-17 · 仅讨论解锁状态的本机 macOS 应用。源码基准为 [SKFIY-NEXT v0.10.6，e2918e7](https://github.com/Sskift/skfiy-next/tree/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df) 和 [EMV，cd427f1](https://github.com/Sskift/EMV/tree/cd427f1368a2b7afbeac4801d40b7fabd07a7832)。下文的代码链接固定到这两个提交，建议部分单独列出。

**优先把点名应用的窗口定位和控件读取移到说话期间。** 例如“在计算器里点击小数点”，临时稿能唯一确定计算器后，就可以在本机定位候选窗口。收到定稿、检查改口、确认目标和权限后，再发出操作。目标控件派发时间应与激活计算器的时间分开记录。

SKFIY-NEXT 给出了可复用的观察方式。客户端按需读取窗口，服务端按应用保留短期状态，收到系统通知就让相关数据失效。它没有持续重建所有应用的控件树。EMV 已在进程内使用 macOS 辅助功能接口（AX），这条短路径可以继续使用。

## 从 MCP 请求到可用的控件

| 阶段 | v0.10.6 的实现与限制 |
|---|---|
| 进入服务 | [MCPServer](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/MCPServer.swift#L67-L106) 从标准输入接收 JSON-RPC，按行排队处理。取消和客户端答复可绕开队列。[tools/call](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/MCPServer.swift#L180-L201) 等待 [ComputerUse.call](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/ComputerUse.swift#L162-L228) 返回。前一条慢请求会影响下一条请求的开始时间。 |
| 确定应用 | [list_apps](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/AppState.swift#L11-L28) 列正在运行的普通应用。[get_desktop_status](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/ComputerUse.swift#L267-L272) 只给锁定和紧急停止等状态。真正读取控件的是 [get_app_state](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/AppState.swift#L63-L101)，它允许启动目标应用。因此 EMV 预取只应解析已经运行的实例。 |
| 列举窗口 | [appWindows](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/AppWindows.swift#L4-L30) 合并 `AXWindows`、焦点窗和主窗，用 `CFEqual` 去重。最多检查 64 个父项，补入 `AXSheets` 和直接子节点中的 sheet 或窗口。这个限制约束展开次数，不截断原始列表。AppKit 保存面板可能由另一进程托管，窗口所有者需另行核对。 |
| 选定窗口 | [buildSnapshot](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/AppState.swift#L322-L346) 默认找焦点窗、主窗，再取列表首项。指定 `window` 时，[chooseWindow](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/AppState.swift#L505-L522) 先查数字 ID，再查规范化标题全等，最后查标题包含，多个匹配则拒绝。展开一扇窗的树，其余普通窗[最多展示 20 条摘要](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/AppState.swift#L435-L451)。EMV 在后台多窗有歧义时应继续要求标题或可靠的先前窗口身份。 |
| 读控件 | [AXTreeBuilder](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/AXTree.swift#L345-L429) 按节点[批量读取属性](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/AXElement.swift#L68-L95)，优先可见行，其次可见子节点，最后普通子节点。按窗口和滚动区域裁剪。遍历预算为 4,000 个节点、深度 60、4 秒，在节点边界检查。角色对应的可执行动作等[另行读取](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/AppState.swift#L346-L359)。 |
| 返回状态 | [窗口状态与差异](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/AppState.swift#L198-L262) 包括版本、元素编号、窗口摘要及可选图像。`structuredContent.tree.cached_nodes` 和 `fresh_nodes` 是属性缓存的命中与未命中计数，不包含全部 AX 往返。`capture` 与 `screenshot_attached` 分别表示采集和附带截图。 |

### 一次读取与后续刷新

用同一个 MCP 服务进程持续访问同一应用。下面是 [get_app_state 的参数](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/ToolSchemas.swift#L176-L187)，假设示例进程和窗口已经存在。第二次的 `since` 要填上一次响应里的真实版本。

```json
[
  {"app":"pid:12345","window":"9876","screenshot":false,"ocr":false,"incremental":true},
  {"app":"pid:12345","window":"9876","screenshot":false,"ocr":false,"incremental":true,"since":"v12"}
]
```

- `screenshot:false` 配合 `ocr:false` 跳过像素采集。只读树会清掉旧截图的坐标映射。`find` 在建树后筛选文本，不能和增量读取组合。[读取与筛选分支](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/AppState.swift#L124-L199)
- `since` 控制编号延续和输出差异。[StateRecord](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/StateChanges.swift#L4-L48) 每个 PID 保留最近 6 次可比较的状态。历史版本和当前编号代次 `epoch` 一致时，旧元素按 AX 身份保留编号，新元素追加。窗口要相同才能输出差异。版本不认识、重新编号、跨窗口或变化过大会返回完整内容。[编号分配](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/AppState.swift#L360-L375)
- `incremental:true` 控制节点读取复用。服务按 PID 懒建观察器，首次读、缺少可延续的版本、缓存过期时重新加载。只传 `since` 仍会读取整棵树。只传 `incremental` 且不带有效版本，下一次也不会复用上次节点。[启用条件](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/AppState.swift#L75-L95)

### 事件何时生效

[AXChangeEvents](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/ChangeEvents.swift#L9-L82) 在应用层尝试注册 23 种通知，至少一种成功才保留观察器。通知到达时立即调用 `onChange`。等待者的 60 毫秒合并窗口不会延迟缓存失效。部分通知注册成功仍可能漏掉真正需要的变化。

[StateReadCache](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/StateReadCache.swift#L7-L56) 将节点属性和动作详情分开缓存，每张表最多 5,000 项。收到 `AXValueChanged` 只丢弃该节点的两份记录，其余已订阅事件全部清空，包括布局、标题、焦点、选中项、菜单、窗口移动和表单弹出。常规输入路径在[开始动作前](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/ComputerUse.swift#L315-L341)清空目标应用缓存。即便没有通知，首次读取后最多连续复用三次，第五次重新加载。距上次重置达到 2 秒也会重新加载。失效只丢弃旧值，下次读取时才加载新值。

另有 [wait_for](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/Waiting.swift#L273-L297) 为长任务等待页面稳定或指定文字。开启通知时，稳定性和文字检查的基础间隔分别是 0.5 秒和 1 秒。通知可提前唤醒，但等待仍有最多 250 毫秒的最小间隔保护。EMV 可以直接响应缓存失效通知，把这类较慢的等待留给需要核实结果的后续步骤。

## 锁定目标与发出动作

1. [AppSession](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/ComputerUse.swift#L23-L76) 记录元素引用、编号代次、已知窗口、选中的窗口、位置和最新截图几何信息。[target](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/ComputerUse.swift#L409-L440) 按应用拿到会话。动作可带 `window_id`，与会话不一致就拒绝。使用坐标时还要[验证位置和大小](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/ComputerUse.swift#L641-L726)。编号只在相应会话中有效。
2. [命名控件](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/Locate.swift#L292-L339) 在当前界面重新求解为元素或坐标。键盘需要单独检查实际接收键盘输入的窗口，后台正在看的窗口可能不同。[键盘目标检查](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/WindowTargeting.swift#L440-L506) 对外部进程托管的输入面板还校验归属。
3. [点击派发](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/Actions.swift#L112-L216) 优先用可访问性动作或设置属性，再考虑给目标进程发鼠标事件。支持 `AXPress` 的菜单可能在已打开时返回超时。EMV 遇到这种未知结果应停止重复派发。[虚拟指针](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/VirtualCursor.swift#L22-L51) 默认异步移动，显式开启等待才会阻塞输入。
4. [结果验证](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/VerifiedActions.swift#L28-L104) 可通过 `expect` 比较动作前后的状态，并拦截未核实的高风险重复动作。常规 [afterAction](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/ComputerUse.swift#L537-L596) 在收到通知并安静约 60 毫秒后继续，缺少可用通知时等到配置上限，默认 [400 毫秒](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/ComputerUse.swift#L139-L144)，之后还可能截图。[前台保护](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/ComputerUse.swift#L325-L345) 在成功完成输入路径后还等待 150 毫秒。以上属于回执路径，会影响串行任务下一步，不能直接算入首个输入事件之前的等待。

上游的[窗口 ID 映射](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/Windows.swift#L16-L25)和部分后台事件路由使用[动态加载的系统私有符号](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/Input.swift#L22-L39)。[鼠标路径](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/Input.swift#L377-L417)还会在移动后等 15 毫秒，普通按下到抬起等 28 毫秒，Chromium 分支另有 100 毫秒的准备等待。这些是特定分支的代码常数。EMV 可以单独复用可见范围裁剪、状态失效和目标复查，继续通过公开 AX 接口操作常规控件。

## 能从测量中得出什么

### 上游公布的 MCP 读取时间

[SKFIY-NEXT 开发记录](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/docs/development.md#L53) 和[测试程序](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/scripts/test_read_modes.py#L20-L58) 报告了本机测试窗口的结果。每种模式仅 5 次，固定顺序，关闭 OCR。计时包围一次 `get_app_state` 工具调用。P95 用最近秩，在 5 次中恰好等于最大值。

| 读取方式 | P50 毫秒 | P95 毫秒 |
|---|---:|---:|
| 截图与控件树 | 204.89 | 495.84 |
| 只读树 | 47.74 | 50.96 |
| 增量读树 | 39.55 | 51.97 |

三个中位数显示，省略截图的差距是 157.15 毫秒，后续增量读取又相差 8.19 毫秒。增量组的 P95 反而高 1.01 毫秒。公开脚本断言至少一次读到缓存，未给出三组完整原始命中明细。这些数字不能推断整条语音链路的收益，也不能用来给 MCP 通信本身定价。

### 单独测本地 MCP 请求往返

**预热后，含客户端 JSON 编解码，750 行合成控件的单次往返 P50 为 0.3386 毫秒，P95 为 0.4446 毫秒。** 这个规模的本地文本传输只占不到一毫秒。应用是否及时响应 AX 请求、是否需要截图、前面是否排着慢任务，仍会决定实际调用要等多久。

[隔离构建脚本](../Tests/Perception/MCP/check-transport.sh) 从同一固定提交提取 [MCPServer.swift](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/MCPServer.swift#L63-L214)、工具定义和 `ToolResult`，保留标准输入逐行读取、排队、JSON-RPC 分发、Swift 任务调度、响应编码和标准输出写入。去掉了桌面执行器和系统权限探测，关闭了浏览器发现。[测试进程](../Tests/Perception/MCP/TransportFixture.swift) 只会返回预生成的内存数据，通过父子进程的匿名管道收发，无服务注册、真实应用操作或模型调用。脚本核对[上游 MIT 许可证](../Tests/Perception/MCP/SKFIY-LICENSE.txt)。

[Python 3.9.6 客户端](../Tests/Perception/MCP/transport.py) 与 Swift 6.3.3 `-O` 测试进程在同一台 arm64 macOS 26.6 上运行。每次发一条，收到完整回复后再发下一条。初始化结束后每种请求预热 32 次，正式测 500 次，逐轮轮换顺序。用 `perf_counter_ns` 单调时钟计时。中位数取排序中点，P95 取排序后的第 475 个样本。每条都在计时外核对响应编号和完整内容。

| 请求 | 请求 / 响应字节 | 写入至读完整行 P50 / P95 毫秒 | 含客户端编解码 P50 / P95 毫秒 |
|---|---:|---:|---:|
| `ping` | 46 / 42 | 0.0550 / 0.0990 | 0.0690 / 0.1243 |
| `get_app_state` 仅状态头 | 147 / 230 | 0.0796 / 0.1435 | 0.0973 / 0.1663 |
| 同一调用，160 行合成控件 | 147 / 9,352 | 0.1189 / 0.1851 | 0.1586 / 0.2421 |
| 同一调用，750 行合成控件 | 147 / 42,982 | 0.2414 / 0.3286 | 0.3386 / 0.4446 |

上表来自[第二轮的 2,000 条原始记录](../Tests/Perception/MCP/stdio-samples.csv)，字节数包含换行符。首轮同规格试跑仅保存汇总，750 行含编解码的 P50 / P95 为 0.4388 / 0.6142 毫秒。两轮差异说明机器负载和调度会影响微秒级测量。两轮均不含启动、工具发现、并发积压、真实控件树构建、图像、授权等待或模型决策。不能直接用上游的读取中位数减去这组中位数来估计 AX 开销。

第一条命令只复算已保存的数据。第二条在本地重新编译并测量。给第二条加 `--raw` 可将逐条 CSV 写到标准输出。

```sh
python3 -I Tests/Perception/MCP/transport.py --summary Tests/Perception/MCP/stdio-samples.csv
bash Tests/Perception/MCP/check-transport.sh /path/to/skfiy-next
```

### 单独测节点缓存

[测试脚本](../Tests/Perception/MCP/check-cache.sh) 从本地 Git 对象读取指定提交，只提取上游通用缓存类并用 Swift `-O` 编译。[测试数据](../Tests/Perception/MCP/CacheFixture.swift) 使用整数键和内存数组，未启动 MCP、读取桌面、请求权限或调用模型。运行环境为 arm64 macOS 26.6、Swift 6.3.3。已有对应提交的本地克隆即可复现。

```sh
bash Tests/Perception/MCP/check-cache.sh /path/to/skfiy-next
```

每组 120 轮，模拟时钟每轮前进 100 毫秒。每个节点一次查找。轮换组别顺序，预热 8 组后测 121 组。下表的 P50/P95 是各组**每轮平均耗时**的分位数，单位为微秒。这里的加载次数只统计访问数组的次数。

| 节点数 | 每轮变化 | 加载次数 | 命中次数 | P50 / P95 微秒 |
|---:|---|---:|---:|---:|
| 160 | 直接读取 | 19,200 | 0 | 0.124 / 0.138 |
| 160 | 无变化 | 4,800 | 14,400 | 13.991 / 17.879 |
| 160 | 单节点失效 | 4,890 | 14,310 | 14.409 / 16.336 |
| 160 | 全部失效 | 19,200 | 0 | 32.153 / 39.496 |
| 750 | 直接读取 | 90,000 | 0 | 0.544 / 0.891 |
| 750 | 无变化 | 22,500 | 67,500 | 70.228 / 83.415 |
| 750 | 单节点失效 | 22,590 | 67,410 | 70.194 / 82.448 |
| 750 | 全部失效 | 90,000 | 0 | 155.124 / 176.771 |

稳定列表减少了 75% 的加载。每轮布局都变化时，一次加载也省不下来，反而多做了字典操作。测试还验证了漏通知时旧值在 1.999 秒仍可命中，第 2 秒才刷新。真实 AX 的代价来自跨进程通信、属性数据和应用当前负载，不能把这里节省的加载比例当作实际节省的时间。

### 离线验证窗口通知

[AXWindowSignal 研究模块](../Tests/Perception/Hybrid/AXWindowSignal.swift) 在后台注册通知，主线程只向调用者传递获准的事件名。应用级订阅可以接到同一进程其他窗口的事件，代价是多刷新几次。调用方可通过 `subscribedEvents` 和 `observesCoreChanges` 区分完整和部分订阅，即使注册成功也需要继续核查目标。

[回归脚本](../Tests/Perception/MCP/check-signal.sh) 先用真实 SDK 做类型检查，运行时只编译 Foundation、[内存模拟环境](../Tests/Perception/MCP/SignalMocks.swift)和[测试用例](../Tests/Perception/MCP/SignalChecks.swift)。五组检查均通过，覆盖权限缺失或撤回、PID 复用、窗口归属错误、部分或全部注册失败、25 个模拟事件名、未知事件过滤、取消、退出及停止后到达的旧回调。没有对真实进程建立观察器。实际应用能否送达每种通知仍需另测。

```sh
bash Tests/Perception/MCP/check-signal.sh
```

## EMV 已有能力与建议改动

下表对照固定的 EMV 提交。右栏是实验建议，尚未计入已发布成绩。

| 位置 | 已有行为 | 建议先做的实验 |
|---|---|---|
| [语音开始](https://github.com/Sskift/EMV/blob/cd427f1368a2b7afbeac4801d40b7fabd07a7832/Sources/EMV/Controller.swift#L337-L379)与[临时稿](https://github.com/Sskift/EMV/blob/cd427f1368a2b7afbeac4801d40b7fabd07a7832/Sources/EMV/Controller.swift#L597-L656) | 在后台锁定原窗口并开始读树，临时稿期间快照超过 1,050 毫秒可刷新。 | 从半句只解析已运行应用与唯一窗口。目标变更时取消旧任务，过期结果不得提交。识别和改口保护期间只读，不激活、不截图、不替用户确认。 |
| [终稿选择](https://github.com/Sskift/EMV/blob/cd427f1368a2b7afbeac4801d40b7fabd07a7832/Sources/EMV/Controller.swift#L762-L815)与[跨应用定位](https://github.com/Sskift/EMV/blob/cd427f1368a2b7afbeac4801d40b7fabd07a7832/Sources/EMV/Controller.swift#L1496-L1557) | 常规前台可用已准备快照，超过 1,800 毫秒重读。点名应用或从主面板发起时，会重新查窗口、按需激活，再读目标场景。 | 提前完成可复用的窗口定位和控件候选查询。已有唯一目标且前台未变时合并重复的在途查询。需要切换的场景，切换事件使旧快照失效，保留候选作为重新定位的提示。 |
| [控件扫描](https://github.com/Sskift/EMV/blob/cd427f1368a2b7afbeac4801d40b7fabd07a7832/Sources/EMV/Desktop.swift#L126-L178) | 默认不截图。广度优先搜索，约 145 毫秒预算、750 个出队项、160 个控件。扫描函数会改用该应用焦点窗或主窗。 | 预读指定文档时显式传入已核对的窗口引用，绝不借用另一个焦点窗。快捷键、滚动和纯窗口命令跳过读树。大型列表优先可见行，缺少可靠可见性时保留原路径。遍历被截断时不可据此推断重名目标唯一。 |
| [派发校验](https://github.com/Sskift/EMV/blob/cd427f1368a2b7afbeac4801d40b7fabd07a7832/Sources/EMV/Desktop.swift#L225-L279)与[窗口执行](https://github.com/Sskift/EMV/blob/cd427f1368a2b7afbeac4801d40b7fabd07a7832/Sources/EMV/WindowActions.swift#L374-L459) | 执行前复查控件、应用和窗口，窗口类动作还核对前后状态。 | 缓存只用于找候选。输入前重读窗口、标题、目标、焦点、安全输入、权限和取消状态。关闭仍须确认，确认后重查窗口集合。遇到未核实的结果先观察，不重复发事件。 |

### 可在进程内试验的接口

| 建议接口 | 行为 |
|---|---|
| `pin(app, title, turn)` | 固定运行实例、PID、窗口 AX 引用、文档标题、话轮和状态版本。仅凭 PID 无法区分应用重启，仅凭窗口引用无法区分同窗换标签。 |
| `prefetch(pin, needsControls)` | 按目标合并相同的在途只读任务。后台执行 AX 访问，返回附带时间、版本、截断标志与候选控件的快照。只存当前任务需要的数据，不缓存文字输入内容。 |
| `invalidate(pid, event, element)` | 订阅可用时即时标记失效。标题、布局、焦点、sheet、窗口和应用实例变化时递增版本。能定位的值变化先让对应节点失效。观察器不可用或关键通知缺失时重新读取。操作前清空可复用状态，应用结束或停止时释放观察器。 |
| `validateAndSend(pin, candidate, final)` | 校验终稿、话轮、用户改口、目标身份和权限。旧版本不得直接发送，陈旧指针坐标不得复用。用户接管、出现模态窗口或目标不唯一时停止。 |

### 如何确认用户真的少等了

[EMV 0.6.1 已有记录](https://github.com/Sskift/EMV/blob/cd427f1368a2b7afbeac4801d40b7fabd07a7832/docs/desktop-06.md#L45-L63) 中，按键和连续模式切换应用各成功 15/18，音尾到系统激活请求的 P50 分别是 337 和 708 毫秒。连续模式有从音尾算起的 680 毫秒续说保护。此类应用切换无需控件树，不能指望节点缓存缩短保护时间。点名应用后再点击时，基准代码已经在 [激活返回处](https://github.com/Sskift/EMV/blob/cd427f1368a2b7afbeac4801d40b7fabd07a7832/Sources/EMV/Controller.swift#L1536-L1556) 记录首发。要判断最后那个按钮有多快，需单独记目标事件。

建议用同一批离线音频和固定测试窗口交替运行现有逻辑、只提前读树、提前读树并按通知失效三组。分别覆盖当前窗口、点名后台应用、同应用多文档和滚动列表。另加切换标签、重名控件、漏通知、弹出保存面板、取消和应用重启。每组同时记录以下数据。

- 单调时钟记录音尾、转写定稿、预取开始和就绪、目标复核、应用激活请求、目标控件派发、控件收到事件和结果核实。指针首帧与人工确认等待单列。
- 主指标用音尾到首个正确目标事件的 P50、P95，以及全部请求中 500 毫秒与 1 秒内正确派发的比例。失败和取消保留在相应任务的分母里，另报错误派发和重复派发。
- 按任务配对计算节省的时间，分别报告控件树实际加载次数、复用次数、超时、失效原因、未完成的预取和冷启动。若读取已完全藏在说话期间，缓存可能只降低系统负载。若定稿后仍在等控件树，才有机会直接缩短等待。
