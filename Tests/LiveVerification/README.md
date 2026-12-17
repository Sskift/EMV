# 在 macOS 上复查 EMV 0.6 系列

## 0.6.9 离屏输入与控件刷新

运行 `make desktop-guard-test` 即可验证离屏的 AppKit 编辑区。脚本把跨进程 AX 调用替换为内存夹具，仅将选区和文字的设置与读回转给当前进程中的编辑器。它还用相同的静态控件树分别跑一次通用轮询和已确认选区后的立即刷新。

要复测 [24 对刷新时间](../../docs/desktop-069.md#哪一段等待缩短了)，在仓库根目录执行以下命令。计时只含从已得到全选回执到准备下一步之间的刷新。测试输出使用临时目录，保留仓库里的基线。

```sh
run_dir="$(mktemp -d)"
./scripts/check-desktop-guard.sh --compare-refresh > "$run_dir/check.log"
sed -n '/^pair,verified,scans,validations,refresh_ms$/,/^24,0,3,3,/p' "$run_dir/check.log" > "$run_dir/refresh.csv"
python3 -B scripts/selection_report.py "$run_dir/refresh.csv"
```

## 从原始数据重算

`make test-desktop-results test-miniwob` 离线复核逐条 CSV、相同声音配对、时间戳、网页奖励和中文回归。无需账号，不会打开应用。指标定义和限制见[安装版实测](../../docs/desktop-06.md)。

要重新生成合成录音，安装 ffmpeg，并在 macOS 准备 Tingting、Eddy（普通话）、Meijia 系统语音。下面的命令用本机「say」写音频文件，裁去尾部静音，不播放、不录音、不调用 EMV 或任何网络服务。它会把 16 kHz 单声道、小端 PCM16 与每项 SHA-256 比较。系统音色和 ffmpeg 版本可能影响字节。

```sh
run_dir="$(mktemp -d)"
python3 Tests/LiveVerification/fixtures.py "$run_dir/voice"
```

## 可选的安装版测试

**以下每个回放命令都会向豆包发送合成音频并消耗额度。** 问答还会使用已配置的推理服务。命令行工具不读取麦克风。请仅使用自己的测试配置和合成音频。建议分批运行，先检查预算。一次批处理不超过 120 秒，单条不超过 10 秒。每条含按键模拟填充 0.16 秒或连续模拟填充 1 秒。语音计费方式和网络重试可能影响实际账单。

从 Launch Services 调用已安装应用，保留该程序已有的权限归属。使用新的输出目录，避免覆盖已有结果。正常使用的开关在 EMV 主窗口中设置。命令中的 `-n` 启动一个只运行这次诊断的进程。

```sh
app="$HOME/Applications/EMV.app"
# 只识别和路由，不能启动或关闭应用。
open -n -g -W --stdout "$run_dir/classify.ndjson" --stderr "$run_dir/classify.err" \
  "$app" --args --classify-replay "$run_dir/voice/Ti-voiceChrome.pcm"
# 只回答问题，调用 DeepSeek。测试时可打开「屏幕回答浮窗」。
open -n -g -W --stdout "$run_dir/answer.ndjson" --stderr "$run_dir/answer.err" \
  "$app" --args --answer-replay "$run_dir/voice/Ti-color.pcm"
```

**下面两组会实际改变前台应用或选区。** 请在独立测试时段运行并保持前台不变。应用启动诊断每批至多 12 条，限定系统自带的时钟、词典和计算器，复核安装路径、包标识和实际前台进程。它不读取这些应用的内容，也不会在其中点击。测试前先打开「打开或切换应用」或已有授权下的「允许桌面控制」。将 `--apps-replay` 改为 `--apps-replay-live` 可比较自动断句。

```sh
open -n -g -W --stdout "$run_dir/apps.ndjson" --stderr "$run_dir/apps.err" \
  "$app" --args --apps-replay "$run_dir/voice/Ti-clock.pcm" \
  "$run_dir/voice/Ti-dict.pcm" "$run_dir/voice/Ti-calc.pcm"
```

文本编辑测试需要有效的辅助功能权限和 EMV 桌面控制。只打开一个新建的临时文本文件，限定全选、移到末尾和移到开头，复核文档路径、窗口、长度和选区。保留未修改的测试文件供检查。将 `--editor-replay` 改为 `--editor-replay-live` 可测自动断句。若前台被更换或无法核对身份，应停止本轮。

```sh
open -n -g -W --stdout "$run_dir/editor.ndjson" --stderr "$run_dir/editor.err" \
  "$app" --args --editor-replay "$run_dir/voice/Ti-select.pcm" \
  "$run_dir/voice/Ti-bottom.pcm" "$run_dir/voice/Ti-top.pcm"
```

输入与结果对照见 [voice.csv](../../docs/data/desktop-06/voice.csv)。`utility` 是预期的系统应用标识，`verified` 还要求状态变化和派发回执。`not-sent` 代表没有确认成功的派发记录，后台可能已经创建进程。`rejected` 表示诊断未接受识别结果或目标变化。只判断语义的 `classified` 不能计入实际完成率。诊断模式的应用限定清单不会限制普通主界面。

[文档定位用例](ranges.csv)还包含「跳到文档末尾」「跳到文档开头」。可按以下顺序运行 9 条按键提交的合成语音。同样计入语音服务用量。

```sh
open -n -g -W --stdout "$run_dir/ranges.ndjson" --stderr "$run_dir/ranges.err" \
  "$app" --args --editor-replay "$run_dir/voice/"{Ti,Ed,Me}-{select,docend,docstart}.pcm
```

### 跨应用预读对照

0.6.3 起可使用独立的本机检查。先打开系统计算器，确认只运行一份。在 EMV 开启桌面控制和「边听边规划」。保持前台空闲。命令不接受额外参数，不开麦也不调用网络，会打开新的临时文档，在计算器与文本编辑间切换六次。实际选择和移入文首、文末只在测试文档生效，文档内容保持不变，结束后留在前台供检查。

```sh
open -n -g -W --stdout "$run_dir/named.ndjson" --stderr "$run_dir/named.err" \
  "$app" --args --named-editor-check
python3 -B scripts/named_editor_report.py "$run_dir/named.ndjson"
```

顺序为全选、文尾、文首各两轮。从无预读开始逐项交替。预读组给同一条带应用名和唯一窗口名的指令预留约 300 ms，定稿后仍须重新核对焦点、标题、文件路径和选区。记录 `prepare`、`lead_ms` 和 `reused`，用来区分计划预读、实际提前时间和是否用上。分别由 `final_to_switch_ms`、`final_to_key_ms`、`final_to_range_ms` 记录定稿到切换请求、实际发键和读回变化的时间。计入浮窗和核验的开销，不含转写或说话时间。若中途失去焦点或无法验证即停止，不会自动续跑。[计分程序](../../scripts/named_editor_report.py)只给六条完整、选区连续且方向正确的结果计时，预读没有命中的情况仍归入尝试预读组。中断的批次请另列原因和完成数。

### 保留中断并对照前台状态

带有明确窗口或发键中断的记录可以用下列命令统计。诊断自行停止后的缺失步骤不会被补齐。提前给出临时稿不代表用到了预读，具体见 [0.6.6 结果](../../docs/desktop-066.md)。

```sh
python3 -B scripts/named_editor_report.py --all-attempts docs/data/desktop-06/named-066/*.ndjson
python3 -B scripts/front_report.py docs/data/desktop-06/front-066 16 17 18
```

[WatchFront.swift](WatchFront.swift) 只观察两份已知系统应用的前台属性。以 `swiftc -parse-as-library -O` 编译，分别传入 `poll` 与 `notify`，第二个参数为两者共享的启动时间基准（macOS Python 的 `time.clock_gettime(time.CLOCK_UPTIME_RAW)*1000`）。输出只含相对时间、应用类别及 EMV 实例数量。不记录窗口名、文档路径、按键或屏幕图像。

实机复测需要已在运行的一份 EMV、计算器和文本编辑。将文本编辑置于前台，再同时启动两份观察程序。两边都开始输出 `read editor editor 1` 后，在 8 秒观察期限内按上节启动新一份 `--named-editor-check`。两边的标准输出分别保存为 `16-poll.txt` 和 `16-notify.txt`，将所在目录和批次号作为 `front_report.py` 参数。两份观察进程不会自行发起切换。为减少观察进程启动顺序的影响，复测时交替先启动哪一份。

### 选区与按钮回执的评分

`editor.csv` 是初始两组音频的原始目标。旧版 `verified` 仅保证动作符合系统识别到的口令，须再次和原始目标比对。`unchanged`、方向相反、没有通过路由的条目保留在分母。0.6.2 起，临时文档还输出 `document_length`、`before_location`、`before_length`、`after_location`、`after_length`。全选对应 (0, N)，文末对应 (N, 0)，文首对应 (0, 0)。所有坐标只来自本次诊断自己创建的固定文本。

独立控件回执用 `--native-replay`，只接受由该进程启动的子窗口。0.6.1 的三条使用 `EMV_TEST_STRATEGY=predict` 和 `EMV_TEST_DIAGNOSTICS=1`，按 Tingting、Eddy、Meijia 的顺序传入 `*-count.pcm`。同一次会话可学习前一条短语。该诊断会调用付费语音和推理服务。原始记录中 `model_start_from_final_ms` 和 `model_end_from_final_ms` 为负数代表发生在定稿前。屏幕动作的发送和对方收到是两次独立计时，未执行时两项均应空白。

## 可选的固定网页和百炼对照

按 [MiniWoB++ 复现步骤](../../docs/miniwob.md) 获取上游仓库。先运行不接收凭据、不请求推理的构建检查。

```sh
Tests/LiveVerification/replay-cloud.sh /path/to/miniwob-plusplus --build-only
```

要在自己的计费账号复测，请在本机通过可信凭据工具向该脚本的标准输入传入单个 JSON 对象，字段为 `base` 和 `key`。参数第二项改为 `--allow-38-requests`，每次最多 38 个付费请求。不要把密钥写入参数、仓库或报告。这项特定复测仅接受百炼北京区域专属域名的 HTTPS 兼容接口和 `deepseek-v4.1-flash-1214`。没有联网授权时请只执行构建。

脚本只提取固定版本的网页，使用非持久 WebKit 并禁止其联网。6 次纯文本回答后，对 4 类任务的 8 个相同种子各做一次真实推理，关闭应用层重试。结果按行写入标准输出。模型只收到测试说明和可见候选。候选通过策略后，测试程序直接点击隔离网页，并记录正常产品是否会要求确认。不会操作用户的浏览器。

## 可选的本机应用名称覆盖检查

下面的离线工具会查看常规安装目录下的应用包元数据和正在运行的普通应用。它对每个名称生成「打开」请求，调用正式的只读启动计划，比较目标的包标识和实际路径。另有 19 种纯文字模板，包括指定文档、最小化、批量关闭、提问和否定。没有读取任何用户窗口或文档，禁止执行计划，不会启动应用或访问网络。输出只有计数和本地查找耗时。普通应用不含后台服务、仅菜单栏应用、系统验证界面和 EMV 本身。

```sh
swift build -c release --target VoiceCore
swiftc -parse-as-library -O -I .build/release/Modules .build/release/VoiceCore.build/*.swift.o \
  Sources/EMV/WindowActions.swift Tests/LiveVerification/AppCoverage.swift -o .build/app-coverage
.build/app-coverage --local-app-metadata
```

运行中和安装目录两组可重合。重名、多实例或测试期间应用被替换都可能导致无法选择，遇到歧义时请人工检查。该指标只说明在这台机器上用显示名称能否找到目标，不测语音转写或控件可用性。

## 单独观察回答浮窗

`swift Tests/LiveVerification/ObserveReply.swift` 是 20 秒的可选本机观察程序。先启动它，等输出 `ready`，再从另一个终端运行上面的 `--answer-replay`。可用 `Me-color.pcm`、`Ti-geo.pcm`、`Me-mac.pcm` 依次测试三轮。只有回放会调用服务并收费。

观察程序只汇总此后从用户应用程序目录新启动的 EMV 进程、浮窗尺寸和进程是否占据前台。使用系统窗口的可见标记、图层和几何信息，不读取窗口名称、图像、像素或显示文字。为避免歧义，验证时不要另开 EMV 进程。轮次之间的暂时消失是下一次请求重置回答产生的。诊断进程在最后一轮完成时直接退出。若程序启动太晚、没有采到进程，须记为无数据。

## 不使用语音或模型的真实桌面复核

开启已安装 EMV 的辅助功能和桌面控制。全程用最上面的指令框，或在另一个测试应用中按 **⌃⌥K**。如果键盘、鼠标或窗口被别人接管，重新检查前台后再继续。

### 系统计算器

在只有本次测试内容的基本模式窗口运行。先说或输入「在计算器里点击数字八，然后点击加号，再点击数字六，再点击等号」。读回结果 14 后保留上一条表达式，紧接着用同样格式输入七、加号、五、等号，再核对结果 12。记下定稿到切换、定稿到第一步以及最后一步的时间。没有语音输入时这些数据不含 ASR。

确认系统计算器处于前台后，可以运行一个只读检查。它记录正式扫描与按等号别名复查的耗时、控件数和读取错误字段计数，不会发送按键或报告表达式。扫描不完整时，单靠找到一个匹配项仍不能认定点击可用。

```sh
run_dir="$(mktemp -d)"
open -n -g -W --stdout "$run_dir/keypad.ndjson" --stderr "$run_dir/keypad.err" \
  "$HOME/Applications/EMV.app" --args --calculator-inspect
```

### 两个相似窗口与没有标题的按钮

[临时测试程序](WindowPair.swift)与 EMV 是独立进程，使用两个真实的 AppKit 窗口。每个窗口只放一个图标按钮，故意省略可访问名称，用于验证找不到标签时的行为。它不请求权限，不访问其他应用。默认版本关闭窗口后丢弃所有结果。

```sh
pair="$(bash Tests/LiveVerification/build-window-pair.sh)" && open "$pair"
```

1. 发送「列出 EMVPair 的窗口」。应返回「晴天」和「晴天归档」。
2. 从「晴天归档」发送 `切换到 EMVPair 的「晴天」窗口`。核对最前窗口确实是「晴天」。发送 `关闭 EMVPair 的「晴天」窗口`，两个标题都有这个关键词，应该停止，两个窗口都保留。
3. 对「晴天」显示编号。看到图标旁的实际编号后说「指向 1 号」，换成屏幕上的数字。两个计数都应保持为 0。重新显示编号后，选择「点击 1 号」并取消，检查没有变化。
4. 再次显示编号，在 10 秒内明确说出编号、核对后确认。只应改变「晴天」的计数。「晴天归档」仍应为 0。编号超过 10 秒就应停止。两个窗口应分别核查。
5. 最后在这个临时程序上试「现在把我的 EMVPair 窗口都关掉」。核对窗口数量，再分别试取消和确认。不要在真实文档或浏览器窗口复现关闭。原进程在最后一次发送后退出时，可能只收到原进程退出的证据，应与逐个读回窗口消失分开记分。

### 同一临时稿和两种设置

[0.6.7 的开关对照](../../docs/desktop-067.md)只用本地临时文档。关闭共享推理上下文，打开回答浮窗。按 [order.csv](../../docs/data/desktop-06/named-067-paired/order.csv) 调整「边听边规划」，1 为打开，0 为关闭。每批在新诊断进程运行一次 `--named-editor-check`。不论开关，六条固定指令的第 2、4、6 条都会先将同样的文本交给 `draft` 并等待约 300 ms。开关关闭时不得复用任何窗口查询。每批结束后核实只关闭刚才新建且没有编辑过的测试文档，恢复原来打开的窗口数。完成后恢复原选项。

若数据中某条有明确中断，使用 `--all-attempts` 保留这一条。按相邻两批中同一位置做配对，缺项不跨批补齐。`focus_reads` 只在实际返回了切换回执后可用。`snapshots` 为成功读取次数，`transient` 为瞬时失败次数，`front` 与 `focus` 分别记下目标进程和目标焦点，`both` 要求同次读到两者。`main_only` 只有主窗口信息，不能据此发键。仅复算不需要桌面权限。

```sh
python3 -B scripts/prefetch_report.py
make test-desktop-results
```

### 比较常驻控制器与原生的激活通知

可选的第三个旁观进程使用正式的 `Control.observeDesktop()`。它的 `note` 行来自控制器发布的应用名，映射为 `editor` 或 `calc`。它与发指令的进程分离，不发送输入，不查控件或屏幕。以下命令从仓库根目录使用 Bash 构建。

```bash
swift build -c release --target VoiceCore
files=()
for file in Sources/EMV/*.swift; do
  if [[ "$file" != Sources/EMV/Application.swift ]]; then files+=("$file"); fi
done
swiftc -parse-as-library -O -D EMV_OBSERVER -I .build/release/Modules \
  .build/release/VoiceCore.build/*.swift.o "${files[@]}" \
  Tests/LiveVerification/WatchFront.swift -o .build/watch-control
```

在 `poll` 和 `notify` 旁边同时启动 `.build/watch-control control "$origin"`，使用三个程序共享的同一毫秒起点。把结果按同批次存为 `20-control.txt` 等文件。若原生订阅与控制器回调在次序或个数上不同，下面的对照会失败。稳定时段计算排除激活后头 55 ms。遇到孤立的实例数量查询空值时原样记录，不算作有效样本。

```sh
python3 -B scripts/front_report.py docs/data/desktop-06/front-066-followup --controller 20 21 22
```

### 0.6.8 的浮窗准备与真实动作对照

[第 40–51 批记录](../../docs/data/desktop-06/named-068)使用提前确定的 [order.csv](../../docs/data/desktop-06/named-068/order.csv)。重复测试请另存新数据，切勿把新测量混入归档。两种条件均开启屏幕回答浮窗、桌面控制和边听边规划，关闭共享推理上下文，并保持相同窗口数。每批需要系统计算器、常驻 EMV 和文本编辑的独立测试文档，临时占用前台。两个开关只控制临时诊断进程的第一次回答框创建方式，均不接收外部指令或文件。

- `--named-editor-cold` 等到首条指令需要显示时才准备浮窗。
- `--named-editor-check` 在创建临时文档前执行一次与常驻入口相同的空闲准备，记录在首条的 `panel_setup_ms`。若关闭浮窗，`prewarmed` 应为假。
- 每批结束，确认文档为此批新建、内容保持不变后将其关闭，再执行下一批。不要关闭未知窗口。记录所有停止与缺失，不得只保留成功批次。
- 定稿后的 `milestones_ms` 从同一起点计时。`feedback` 和 `preflight` 夹住意图反馈调用，`focused` 在收到同时核实前台和焦点的结果后记录，`dispatch` 在进入分派前记录。实际系统调用用 `final_to_switch_ms` 和 `final_to_key_ms`。派发后的 `final_to_range_ms` 要求选区实际变化且符合预定目标。
- 每次启动和终止辅助观察进程的办法同上。在采样不足时先核对相邻事件。第 49 批的一段只有 78.64 毫秒，使用 `--allow-short` 后允许该段不计分。相邻事件超过 85 毫秒而没有有效读数时检查仍会失败。

以下命令不占用桌面前台或读取任何屏幕图像。前两条仅检查已存记录。最后一条重新测量隐藏状态下的布局，用 20 个短进程输出分组、预处理时间、两次创建及布局的累计耗时，单位为毫秒。

```sh
python3 -B scripts/panel_report.py
python3 -B scripts/front_report.py docs/data/desktop-06/front-068 --allow-short 40 41 42 43 44 45 46 47 48 49 50 51
bash Tests/LiveVerification/hidden-panel.sh
```

### 对照两扇普通窗口实际关闭的时刻

默认的 `EMVPair` 会在最后一扇窗关闭时立即退出。要让 EMV 在目标进程消失前读回窗口列表，可用可选的延迟退出版本。只运行一份测试程序，先核对目标为「晴天」和「晴天归档」，再在 EMV 主面板提交「现在把我的 EMVPair 窗口都关掉。」。第一次取消，确认两扇窗仍在，第二次再提交并确认。只对这个专用程序操作。

```bash
pair="$(bash Tests/LiveVerification/build-window-pair.sh --receipts)"
log="$(dirname "$pair").receipts/events.csv"
open "$pair"
# 通过 EMV 完成以上两轮试验后，再查看该测试程序自己的回执
cat "$log"
```

`--receipts` 为每次构建绑定一个新目录。这个测试程序没有路径参数，只记录自身窗口的关闭回调。每行依次是事件、已触发回调的不同窗口数、相对启动的微秒数，事件为 `start`、`sun`、`archive`、`grace_end`。第二个回调发生后至少等 3 秒再请求退出。回调只说明窗口即将关闭。还须核实 EMV 读回窗口集合、进程状态及是否中途追加了另一条指令。原回执目录已存在时程序拒绝启动，重测需重新构建。

### 验证目标编辑器有没有真正选中文字

用 `bash Tests/LiveVerification/build-selection-targets.sh` 构建两份本机测试程序。它们共享同一份 Swift 代码。一次打开一份，检查没有同名程序。在 EMV 主面板输入「在 EMVEditBare 里点击核验输入框」，另一组改用 EMVEditMenu。确认面板默认目标是刚打开的测试程序，输入框为空并且获得焦点，然后逐条输入下表内容。

| 指令 | 目标编辑器的预期读数 |
|---|---|
| 输入 EMV ready | `utf16 9   range 9 0` |
| 全选 | 正确选中时为 `utf16 9   range 0 9`。无全选菜单时 0.6.8 的快捷键可能保持原状态 |
| 输入 OK | 已选中时结果为 `OK`。未选中且光标在末尾时为 `EMV readyOK` |

测试程序只显示自身文本框的 UTF-16 长度、选区起点、选区长度。没有键盘监听、读取其他程序、文件记录或网络请求。第二次输入只用于这些可随时丢弃的测试程序。真实编辑器没有确认选区时应停止。对照结果在 [0.6.8 记录](../../docs/desktop-068.md#发出快捷键与确认选区) 中。
