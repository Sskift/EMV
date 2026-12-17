# SKFIY-NEXT 如何读取桌面，EMV 哪一步值得提前做

2026-12-17 · 源码对照基准为 [SKFIY-NEXT v0.10.6，e2918e7](https://github.com/Sskift/skfiy-next/tree/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df) 与 [EMV 0.6.5，11de41a](https://github.com/Sskift/EMV/tree/11de41a65444533076efca8359ddbaf1c01ea918)。文末单列 [0.6.6 的改动和跨应用实测](desktop-066.md)。

**跨应用控制优先减少重复的窗口读取。** 同机传回 750 行合成控件，预热后的 MCP 往返中位数为 0.339 ms。EMV 已在进程内直接调用 macOS 辅助功能接口（AX），能在说话期间提前查找已运行的应用和文档。切换到目标窗口后，还要核对焦点并按需读控件，才能发送真正的点击或按键。

SKFIY-NEXT 按需读取单个应用，短期复用节点属性，通过事件让旧数据失效。EMV 采用了更小的观察范围，只有明确的多步任务会在步骤之间根据通知提前复查。两个项目都没有持续重建所有桌面应用的控件树。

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

### EMV 0.6.5 的通知能提前多少

[AXWindowSignal](https://github.com/Sskift/EMV/blob/11de41a65444533076efca8359ddbaf1c01ea918/Sources/EMV/AXWindowSignal.swift#L137-L182) 已接入 [Controller.runSequence](https://github.com/Sskift/EMV/blob/11de41a65444533076efca8359ddbaf1c01ea918/Sources/EMV/Controller.swift#L1086-L1157)。通用观察器支持 25 种通知。真正执行明确多步指令时只尝试订阅其中五种，分别为值、布局、新控件、选中子项、选中行的变化。它在首个动作前异步启动，不等待注册完成，序列结束时停止。订阅挂在目标应用上，同一进程的其他窗口也可能触发通知。

[StepChanges.read](https://github.com/Sskift/EMV/blob/11de41a65444533076efca8359ddbaf1c01ea918/Sources/EMV/AXWindowSignal.swift#L197-L280) 仍依次等待 18、48、100、190 ms。忽略读取耗时时，四次常规复查约落在第 18、66、166、356 ms。只有刚完成的步骤无需人工确认，并且要核对选中状态、寻找新出现的控件或使用已绑定的计算器键盘，才允许一次额外的提前读取。每次都重新检查原窗口、文档标题、对话框和目标状态。通知只会唤醒读取，不能授权点击。没有通知时仍能按原定时器继续。

[事件回归](../Tests/Perception/MCP/check-signal.sh)在真实 SDK 上做类型检查，运行时只使用 Foundation 与[进程和事件桩](../Tests/Perception/MCP/SignalMocks.swift)。[用例](../Tests/Perception/MCP/SignalChecks.swift)覆盖权限缺失与撤回、PID 复用、归属错误、部分注册失败、停止后的回调，以及多步任务的五类通知和取消。

[配对计时](../Tests/Perception/StepTiming/README.md)直接编译生产调度器，复用同一组模拟进程和通知。两轮各 380 对，使用真实异步计时器，预先完成模拟注册。表中是旧等待耗时减新耗时的逐对中位数，正值表示节省。可查[第一轮逐组结果](../Tests/Perception/StepTiming/paired.csv)。

| 场景 | 每轮对数 | 第一轮节省 | 第二轮节省 |
|---|---:|---:|---:|
| 0–100 ms 的八种就绪时间，通知同步到达 | 160 | 19.721 ms | 20.062 ms |
| 40 ms 就绪，无通知 | 20 | −0.021 ms | −0.014 ms |
| 40 ms 就绪并通知，每次读 10 ms | 20 | 41.024 ms | 41.904 ms |
| 同上，13 ms 时先收到噪声 | 20 | −7.648 ms | −8.704 ms |

当噪声触发的读取跨过下一次检查期限时，后续检查也会推迟。两轮中，每轮 20 对始终没有可用目标，旧版一共读 80 次，新版读 100 次，两边都没有返回就绪。每轮 60 对取消均生效。测试没有操作派发路径，没有实测系统应用发通知的频率，更没有测量语音到首个点击的时间。

```sh
bash Tests/Perception/MCP/check-signal.sh
bash Tests/Perception/StepTiming/run.sh
```

## EMV 0.6.5 如何锁定窗口

以「在文本编辑的『上周计划』窗口里全选」为例，应用和文档可以提前定位，发送按键仍要等到目标窗口成为前台。

| 阶段 | 已实现的行为 |
|---|---|
| 记录起点 | [应用切换通知](https://github.com/Sskift/EMV/blob/11de41a65444533076efca8359ddbaf1c01ea918/Sources/EMV/Controller.swift#L185-L219)只记住最近的普通外部应用。开始指令时，[prepare](https://github.com/Sskift/EMV/blob/11de41a65444533076efca8359ddbaf1c01ea918/Sources/EMV/Controller.swift#L345-L391) 记录实际前台 PID，先锁定焦点窗或主窗。主面板发起的请求还会记下外部文档标题。完整文字问答可跳过读取，点名应用的文字命令先只读原窗口。 |
| 语音预读 | [SpokenWindow 和 EarlyWindow](https://github.com/Sskift/EMV/blob/11de41a65444533076efca8359ddbaf1c01ea918/Sources/EMV/SpokenWindow.swift#L29-L103) 只接受带应用名的部分低风险控件命令、全选和文首文末跳转。开启并行预测、允许桌面控制且已有 AX 权限时，[临时稿](https://github.com/Sskift/EMV/blob/11de41a65444533076efca8359ddbaf1c01ea918/Sources/EMV/Controller.swift#L632-L645) 可为已运行的目标应用准备聚焦计划。每轮最多发起三次，应用和标题都相同时复用，从开始算起不足 750 ms 有效。不会为另一个应用提前读树、启动应用、切换窗口或截图。 |
| 终稿选择 | [终稿](https://github.com/Sskift/EMV/blob/11de41a65444533076efca8359ddbaf1c01ea918/Sources/EMV/Controller.swift#L728-L740) 只取已完成且仍匹配的计划。未完成就重新查，不排队等旧任务。只有准备切换到另一进程时才复用。[普通前台路径](https://github.com/Sskift/EMV/blob/11de41a65444533076efca8359ddbaf1c01ea918/Sources/EMV/Controller.swift#L830-L858) 可以用已有控件快照，超过 1,800 ms 重读。终稿已知的快捷键、滚动或显式 OCR 等路径按需只读窗口。 |
| 激活与回读 | [resolveTarget](https://github.com/Sskift/EMV/blob/11de41a65444533076efca8359ddbaf1c01ea918/Sources/EMV/Controller.swift#L1592-L1671) 先验证目标。切换前检查改口、权限、取消和原前台 PID。[WindowPlan.execute](https://github.com/Sskift/EMV/blob/11de41a65444533076efca8359ddbaf1c01ea918/Sources/EMV/WindowActions.swift#L478-L610) 重读应用实例、窗口集合、标题、焦点约束及最小化状态。切换后核对前台 PID、窗口身份和文档标题。窗口还在变化时，间隔 24 ms 重试观察，不重发动作。0.6.5 的[焦点读取](https://github.com/Sskift/EMV/blob/11de41a65444533076efca8359ddbaf1c01ea918/Sources/EMV/WindowActions.swift#L867-L888)在缺少 `AXFocusedWindow` 时会退回 `AXMainWindow`。主窗与实际接收键盘的窗口可能不同，输入前仍要[核对焦点控件及其所属窗口](https://github.com/Sskift/EMV/blob/11de41a65444533076efca8359ddbaf1c01ea918/Sources/EMV/Desktop.swift#L822-L848)。 |
| 按名称或编号点击 | [常规扫描](https://github.com/Sskift/EMV/blob/11de41a65444533076efca8359ddbaf1c01ea918/Sources/EMV/Desktop.swift#L298-L384) 预算为 145 ms，最多取出 750 项、保留 160 个控件。窗口与已固定的 AX 引用不符时停止。截断后按名称点击会[限时复查同名和别名](https://github.com/Sskift/EMV/blob/11de41a65444533076efca8359ddbaf1c01ea918/Sources/EMV/Desktop.swift#L562-L604)，复查预算 240 ms。系统计算器具备[受限的完整键盘核验](https://github.com/Sskift/EMV/blob/11de41a65444533076efca8359ddbaf1c01ea918/Sources/EMV/Desktop.swift#L505-L560)。[编号点击](https://github.com/Sskift/EMV/blob/11de41a65444533076efca8359ddbaf1c01ea918/Sources/EMV/Desktop.swift#L654-L775) 还须核对原编号、中心点命中、所属进程和父子关系。 |
| 显式屏幕文字 | [WindowText](https://github.com/Sskift/EMV/blob/11de41a65444533076efca8359ddbaf1c01ea918/Sources/EMV/WindowText.swift#L44-L149) 只在明确指定屏幕文字时截取前台单窗，用本机 Vision 识别。实际点击须经手动确认、二次识别和发送前复核。若唯一遮挡是精确整屏的系统 Dock 图层，还需[认证进程和检查五个命中点](https://github.com/Sskift/EMV/blob/11de41a65444533076efca8359ddbaf1c01ea918/Sources/EMV/WindowText.swift#L315-L449)。视频连续采集、变化区域裁剪仍属于[离线视频研究](video-perception.md)。 |

SKFIY-NEXT 的节点缓存和 EMV 的提前定位有不同的有效期、复用范围与验证条件。EMV 的多步路径每次重新读取目标。将控件树长期保留、按通知丢弃变动节点仍是研究方向。[合成面板对照](perception.md#旧按钮仍然存在为什么还会点错)中，仅按 AX 通知失效并复查一个按钮，在 330 个应停止场景中误触发 60 次，原因包括未被通知的同名冲突。该实验使用同进程面板，不能作为真实桌面的错误率。

## EMV 0.6.6 的多窗口改动

1. **共享主面板初选时的窗口列表。** 用户从 EMV 主窗口说「点击增加计数」时，目标沿用开始指令时锁定的外部文档。0.6.5 先通过 [actionWindow](https://github.com/Sskift/EMV/blob/11de41a65444533076efca8359ddbaf1c01ea918/Sources/EMV/WindowActions.swift#L37-L52) 取一次窗口列表，再为[切换计划](https://github.com/Sskift/EMV/blob/11de41a65444533076efca8359ddbaf1c01ea918/Sources/EMV/Controller.swift#L1625-L1656) 取第二次。0.6.6 的[窗口计划](https://github.com/Sskift/EMV/blob/8d724b39576ffcde5cca677f7f317996ebc93be6/Sources/EMV/WindowActions.swift#L411-L426)保留原锚点，复用同一份初选快照。调用方要核对目标 PID，原应用名、标题、锚点和窗口身份都要吻合。正式切换前独立复核，切换后再回读。
2. **聚焦时优先匹配唯一完整标题。** 借鉴 SKFIY-NEXT 的 [chooseWindow](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/AppState.swift#L505-L522)。同时存在「项目」和「项目归档」时，指定「项目」可以直接定位前者。若有多个完整匹配，或只给片段且有多扇窗符合，继续停止。标题比较忽略大小写、全半角和首尾空白。关闭、最小化、恢复、缩放及全屏的歧义检查维持原样。

[窗口回归](../Tests/Windows/WindowActionsTests.swift)模拟 1、3、40 个同名文档，指定同一窗口身份和标题。首次回读成功时，初选、切换前复核和切换后回读合计从 4 次窗口快照降到 3 次。[MacWindows.snapshot](https://github.com/Sskift/EMV/blob/11de41a65444533076efca8359ddbaf1c01ea918/Sources/EMV/WindowActions.swift#L867-L939) 对应用根节点和窗口列表中每扇窗分别批量读属性，还可能读取焦点元素及其顶层。列表有 40 扇窗时，少取一次完整快照可省掉至少 41 次批量属性调用。这里测量的是模拟读取次数，未实测节省的毫秒数。原窗口的初始锁定、切换后读树和派发保护仍然存在。

3. **保留后台时的切换能力。** 已打开桌面控制并明确点名应用时，[激活路径](https://github.com/Sskift/EMV/blob/8d724b39576ffcde5cca677f7f317996ebc93be6/Sources/EMV/WindowActions.swift#L898-L929)在发起切换前判断目标是否支持写入 AXFrontmost。只有确认不支持时才采用另一种方法，不重复发送不确定的请求。唤起应用后还要核对原进程及窗口。

[真实操作](desktop-066.md)中，从外部程序切到系统计算器并算出 8+6，定稿后 81 ms 发起切换，258 ms 发出首个数字，505 ms 发出等号，读回结果 14。反方向切回测试窗口并点击计数按钮分别为 78 和 163 ms。这些都是单次文字指令的时间。

[两个独立进程的同步读数](desktop-066.md#每-24-毫秒读前台是否可靠)显示，即使查询间隔小于 27 ms，未订阅系统切换通知的进程也可能持续返回上一个应用。只有读取而缺少有效更新，会影响本机调用和外置 MCP 服务两种实现。通知本身仍然不能替代发键前的目标检查。

## 500 毫秒应该看哪一个时间

[0.6.5 的派发记录](https://github.com/Sskift/EMV/blob/11de41a65444533076efca8359ddbaf1c01ea918/Sources/EMV/Controller.swift#L1009-L1024)中，面板的[本次时间线](https://github.com/Sskift/EMV/blob/11de41a65444533076efca8359ddbaf1c01ea918/Sources/VoiceCore/DispatchHistory.swift#L1-L33)可分别显示切窗请求、首个目标动作、多步命令的末次动作。历史分组只记录每条语音指令的首个系统动作，可能是激活请求。跨应用指令是否在 500 ms 内命中，应以音尾到首个正确目标按键或点击为准，再单独记录目标程序何时出现预期变化。

历史安装版从系统计算器切到已知文本编辑文档，分别做全选、文首、文末。以下是同一任务逐对比较后节省时间的中位数。起点是**完整文字指令可用**，没有播放语音或调用模型。

| 版本与原始记录 | 完整配对 | 发起切换 | 发目标按键 | 读到正确选区 |
|---|---:|---:|---:|---:|
| [0.6.3](desktop-06.md#真实切换与发键分开比较) | 15 | 44.5 ms | 21.7 ms | 9.1 ms |
| [0.6.4](desktop-064.md#真实计算器切换到文本编辑) | 3 | 71.93 ms | 76.88 ms | 71.74 ms |

预读提前量由测试程序提供，约 300 ms。0.6.3 的 31 次尝试中一次因安全输入中断，15 次预读中 14 次命中，未命中那次仍在配对内。0.6.4 的 6 次均读到预期选区。两个版本的样本量和运行环境不同，不宜据此判断版本间加速幅度。0.6.6 的批量诊断有大量中断，完整批次分别关闭了预读或开启性能采样，未混入这个配对表。

下一轮应分别测量点名应用和从主面板沿用上一文档两条路径，交替执行相同的单窗、多窗、同名和切换标签任务。把错误、取消和超时纳入总请求数，同时记录按键提交与连续聆听两种模式的音尾、定稿、切窗、目标派发和回读时间。[连续模式的 680 ms 续说保护](https://github.com/Sskift/EMV/blob/11de41a65444533076efca8359ddbaf1c01ea918/Sources/VoiceCore/CorrectionFence.swift#L13-L24)与识别并行，单独加速窗口查询不能消除这段等待。

## 0.6.7 复测的前台时效

[真实桌面记录](desktop-067.md)显示，在本机 17 批快速切换中，同样约 26 ms 读取一次前台状态，订阅过激活通知的进程在稳定时段有 1,385/1,385 个样本与通知一致。只轮询的进程为 940/1,387。它们来自相同的 99 个任务，不能作为上千次独立试验。发出操作的诊断进程在 99 次中都核实了预期前台和焦点，但有一次仍然没有发键回执。仅收到通知不足以证明操作成功。

[SKFIY-NEXT 的前台识别](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/Apps.swift#L283-L290)优先核对辅助功能焦点，必要时回退到工作区。单纯轮询的结果不能套用到它的 MCP 服务。对 EMV 而言，带同样临时稿时，开启预读对 16 对任务的发键节省中位数为 19.25 ms。先获取目标，派发前再查身份和焦点，保留了可观测的时间收益。

## 一次慢读取会不会挡住下一条指令

2026 年 12 月 18 日，在同一台 Mac 上重新编译了本地 SKFIY-NEXT 的 [MCPServer.swift](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/MCPServer.swift#L86-L107)。这个版本按先到先服务的顺序处理请求，取消通知可以绕过队列。[服务端等待工具任务返回](https://github.com/Sskift/skfiy-next/blob/e2918e79da7e3e0a0bc2cbd4341940f28e7fe7df/Sources/SkfiyKit/MCPServer.swift#L180-L203)，再决定是否给客户端回包。已经收到取消消息的任务，仍可能需要时间才能真正结束。

本实验用原版请求处理、取消、序列化和管道传输代码。执行器只返回合成控件，不链接真实桌面操作。先让一条测试读取挂起 48、145 或 205 毫秒。测试执行器用单独的管道通知客户端读取已经开始，约 12.5 毫秒后模拟最终指令到达，请求 160 行合成控件。每轮旋转条件顺序，每种组合 10 次，两轮共 300 次。计时从构造新请求开始，包含必要时写入取消通知、等待响应以及客户端 JSON 解码。两条请求的编号、内容和最终取消状态都逐条校验。基准组单发轻量请求，不启动慢任务。

| 新请求的耗时中位数，毫秒，首轮 / 复跑 | 48 ms 慢读取 | 145 ms 慢读取 | 205 ms 慢读取 |
|---|---:|---:|---:|
| 只有轻量请求 | 0.32 / 0.35 | 0.23 / 0.28 | 0.27 / 0.24 |
| 同一队列等待旧读取结束 | 40.66 / 40.56 | 139.20 / 138.04 | 198.88 / 201.68 |
| 取消，旧读取立即响应 | 0.33 / 0.52 | 0.33 / 0.38 | 0.31 / 0.35 |
| 取消，旧读取仍须等待完成 | 40.21 / 40.58 | 139.68 / 139.58 | 202.73 / 202.41 |
| 两个独立的读取进程 | 0.32 / 0.42 | 0.32 / 0.35 | 0.36 / 0.45 |

**要优化的是过期读取占用队列的时间。** 205 毫秒组分开读取时，首轮前台查询只用 0.36 毫秒，旧任务真正完成仍用了约 213 毫秒。分开处理没有节约旧任务的计算开销。并发访问同一个真实应用仍可能在目标程序的主线程上串行。实验中的耗时由夹具注入，不能当作真实 OCR、辅助功能或语音操作的延迟。

[EMV 的 EarlyWindow](../Sources/EMV/SpokenWindow.swift)只取已经完成且仍有效的预读，定稿时没有结果就走正常读取，不在原任务后面等待。已安装版的[实际回执](desktop-068.md)中，两条未复用预读的指令均完成并读到预期选区。将来若增加独立的视频观察服务，建议它只发布最近一次完成的候选并附上窗口身份和版本。负责执行的进程只取现成结果，保留唯一的输入通道。切换应用、用户改口或同名冲突时要在当前窗口重新核对。不要让两个进程都能向桌面发出同一条输入。

[首次 150 条记录](../Tests/Perception/MCP/queue-samples.csv) · [复跑 150 条记录](../Tests/Perception/MCP/queue-repeat.csv) · [测量和验证脚本](../Tests/Perception/MCP/queue_delay.py) · [合成执行器](../Tests/Perception/MCP/TransportFixture.swift)

```sh
python3 -I Tests/Perception/MCP/queue_delay.py --summary Tests/Perception/MCP/queue-samples.csv
python3 -I Tests/Perception/MCP/test_queue.py
bash Tests/Perception/MCP/check-transport.sh /path/to/skfiy-next --queue
```
