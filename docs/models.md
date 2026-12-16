# 速度从哪来，哪些方案值得继续

2026-12-16 · Apple M5 Pro · [真实点击](overlap.md) · [原始数据](data) · [模型统计代码](../scripts/model_report.py)

EMV 采用[豆包流式语音识别 2.0](https://docs.volcengine.com/docs/doubao-voice/real-time-speech-recognition?lang=zh) 和工作空间中的 `deepseek-v4.1-flash-1214`。启动连接和找控件与说话并行。定稿后，明确的口令直接走原生规则，其余才复用或请求模型。以下是独立的组件测试。把它们的中位数相加不能得到端到端延迟。

## 分帧、断句和收尾

每条 PCM 都用真实时钟发送，计时从文件末尾开始。这一页的 ASR 终点为 completed 事件。和主表的「估计的最后有声帧到 AXPress」有不同的起止点。文本比较去除句末常见标点并统一 1 和一，不影响执行时更严格的校验。

**第一组**用 8 个短句测试 7 种设置，[保留每次临时稿及其到达时间](data/ab-speech-ab.csv)。输入是 16 kHz、单声道，20 ms 对应 640 字节。以下为所有尝试的 P50，含转写错误，不对速度做成功样本筛选。

| 设置 | 文本一致 | 定稿 P50 · ms |
|---|---:|---:|
| 20 ms 包，松键后补 240 ms 静音，close | 8/8 | 303.0 |
| 40 ms 包，同上 | 7/8 | 307.0 |
| 80 ms 包，同上 | 7/8 | 317.5 |
| 20 ms 包，补 160 ms 并用 commit | 7/8 | 276.5 |
| 20 ms 包，尝试 accelerate 扩展 | 7/8 | 271.5 |
| 20 ms 包，服务端 VAD 200 ms | 8/8 | 430.5 |
| 40 ms 包，服务端 VAD 200 ms | 8/8 | 423.5 |

commit 组同时改变了静音长度，无法单独归因。扩展参数存在于请求，服务器是否实际采用无法确认。56 次中，首次与定稿文字相同的临时稿到定稿的时间差中位数只有 **14 ms**。只等字都一致再发模型请求，通常省不了一个网络往返。

**第二组**用 6 个有代表性的句子测试不同尾部补零，保留容易出现重复词和截断的样本。[逐条数据](data/ab-speech-tail.csv)

| 20 ms 包，默认 low | 文本一致 | 定稿 P50 · ms |
|---|---:|---:|
| 尾部不补静音 | 4/6 | 207.5 |
| 补 160 ms | 6/6 | 296.5 |
| 补 240 ms | 4/6 | 297.0 |
| 补 480 ms | 5/6 | 308.0 |
| 握手后立即先送 160 ms 静音，结尾补 240 ms | 6/6 | 286.5 |
| 识别改为 medium，结尾补 240 ms | 6/6 | 407.0 |

无尾部静音时「点击减少」被截成「点击」，「把这个数字加一」丢了数量。补 240 ms 时有两次重复名词。0.4.2 源码在松键时快速发送两个 80 ms 块再结束，不为这 160 ms 额外睡眠，计费音频仍会变长。0.4.1 实测版是三个 80 ms 块。新设置优先保留短句完整性。6 条不足以证明某个长度在所有声音和麦克风上最优。

## DeepSeek 思考、首个内容和完整动作

[百炼参数文档](https://help.aliyun.com/zh/model-studio/deepseek-api) · [思考强度](data/ab-effort.csv) · [传输](data/ab-wire.csv) · [提示词](data/ab-prompt.csv) · [候选分组](data/ab-branch.csv)

| 配置 | 整体正确 | 首个内容 P50 · ms | 完整回复或结束 P50 · ms |
|---|---:|---:|---:|
| `enable_thinking=false` | 6/6 | 447.0 | 518.3 |
| `enable_thinking=true` 和 `reasoning_effort=low` | 5/6 | 672.7 | 727.9 |
| 关闭思考并附 low | 6/6 | 430.2 | 503.9 |
| 单次非流式 | 6/6 | — | 490.8 |
| SSE | 6/6 | 407.2 | 471.3 |
| 原通用提示词 | 7/10 | 499.7 | 542.9 |
| 短编号选择 | 9/10 | 410.3 | 466.0 |
| 随机调换控件顺序的分组选择 | 6/8 | 470.3 | 586.6 |

前 3 行是一组，随后两行和提示词两行分别为独立实验。每个配置仅有 6–10 次。开启 low 时出现了推理内容，1 次在测试的 64 token 预算内截断，计入结束时间，不计入正确。关闭思考后附加 low 少了约 14 ms，但没有证据证明这个参数在关闭思考时仍生效。采用 `enable_thinking=false` 和 SSE，短选择最多 12 token，分组最多 16。若截止时没有收到完整一行或正常结束信号，拒绝执行。不能以首个数字作为点击号，1 可能只是 12 的开头。

## 在豆包转写时准备动作

[录制的输入时序](data/ab-speech-ab.csv)和[补零时序](data/ab-speech-tail.csv)共 92 条。排除 9 条定稿不一致和 12 条无需模型的直接点名，剩 71 条，对应 8 个不同说法。每条从空的说法记忆开始，用 [Swift 状态机](../scripts/trace-lead.swift)重放相同的增量稿。这里假设上下文固定、模型始终能正确且完整地返回，**没有调用真实模型或发送任何点击**。提前量是定稿时刻减去最后仍能复用的请求发起时刻，未命中记 0。

| 策略 | 文字匹配 | 预请求次数 | 可提前的中位数 · ms | 至少可提前 500 ms |
|---|---:|---:|---:|---:|
| 只用精确临时稿 | 65/71 | 133 | 17 | 0/71 |
| 0.4.1 分组、候选及第一分句 | 63/71 | 83 | 708 | 43/71 |
| 0.4.2 同一策略，允许跳过的前缀和限定词 | 70/71 | 83 | 941 | 61/71 |

精确临时稿命中率高，却常在最后一刻才出现。新代码能在「帮我找出打了」已到达时恢复仍成立的分组，在「看一下那些」后继续等具体对象。每个预测文本都保留原来的修饰词。定稿必须匹配完整候选。真实请求还要过控件一致性、模型答复、焦点和权限检查。**61/71 只说明有足够长的计算窗口，不能当成 500 ms 内点对的次数。** 改动参考了这批记录，结果存在样本内拟合。

## 本地模型

[运行脚本](../scripts/local_models.py) · [音频清单与哈希](data/local-inputs.csv) · [三种语音模型](https://k2-fsa.github.io/sherpa/onnx/pretrained_models/small-online-models.html) · [SenseVoice](https://github.com/FunAudioLLM/SenseVoice) · [Qwen3 MLX](https://huggingface.co/mlx-community/Qwen3-0.6B-4bit/tree/73e3e38d981303bc594367cd910ea6eb48349da8)

相同的 33 条合成指令，已知松键时间，每次单独开流。sherpa-onnx，CPU 三线程。排除首次载入，保留首次解码。流式模型在文件结束后立即提交 720 ms 零值，墙钟没有等这段时间。SenseVoice 需要整条音频，结束后才解码。这里只计出字，不含自动断句、语义推理或电脑操作。比较移除常见标点、空白，统一一和 1、零和 0。

| 引擎和原始数据 | 中文文本相符 | 松键至出字 P50 · ms | 首次加载 · ms |
|---|---:|---:|---:|
| [Zipformer small CTC int8](data/local-small720.csv) | 18/33 | 15.98 | 274.8 |
| [Zipformer zh int8](data/local-zip720.csv) | 26/33 | 37.43 | 1143.8 |
| [SenseVoice int8](data/local-sense.csv) | 28/33 | 31.89 | 419.4 |

[初次 small](data/local-small.csv) 和[初次 zip](data/local-zip.csv)分别为 16/33、24/33，没有完整记录当轮补零参数，未并入主表。不同模型不能直接与不同样本的云端结果排名。

**把本地识别当作提示。** 有 67 条云端记录能配到同一条合成语音的本地流，相同说法在不同云端参数下复用了同一段本地记录。约束本地只可建议第一次分组，云端负责修订和定稿。原策略 79 次预请求中有 57/67 条取得至少 500 ms 提前量。加入 Zipformer 或 small 后均为 91 次预请求、58/67 条。Zipformer 的配对提前量增益中位数 38.3 ms，small 为 0。实际并发还需要 CPU、内存和额外部署。当前保留双模型，无常驻本地模型服务。[重放明细](data/draft-lead.csv)

**把小模型当作意图判断。** [Qwen3 0.6B 4-bit](data/local-weak.csv) 在 MLX 上关闭思考、贪心解码、最多生成 12 token。30 条命令包括 16 条应命中和 14 条应拒绝，每条用 3 个确定的控件排列。固定随机种子，不在电脑上执行。数字协议有格式不合法、总是拒绝的现象。[增加示例](data/local-few.csv)后最好的原名输出提示也仅 49/90 正确，P50 为 29.66 ms，42 个应拒绝的案例里有 28 个仍选择了按钮。它不适合充当自动点击授权器。

### 无云端复现

```sh
python3 scripts/model_report.py
python3 scripts/trace_lead.py --baseline --hybrid
```

本地模型复跑另需 Python 3.13、`numpy==2.5.5`、`sherpa-onnx==2.0.4`，苹果芯片上跑 Qwen 另需 `mlx-lm==0.32.2`。使用已解压的模型目录，输出路径必须是新文件。语音输入可由脚本生成，也能用 `--samples` 读取原始目录。`--fast` 只做识别准确率复核，不报告实时松键延迟。所有模型在独立进程中运行，退出释放资源。

```sh
python3 scripts/local_models.py small "$SMALL_DIR" --output small-test.csv
python3 scripts/local_models.py zip "$ZIP_DIR" --output zip-test.csv
python3 scripts/local_models.py sense "$SENSE_DIR" --output sense-test.csv
python3 scripts/local_models.py weak "$QWEN_DIR" --output weak-test.csv
python3 scripts/local_models.py few "$QWEN_DIR" --output few-test.csv
```

| 文件 | 本次文件 SHA-256 |
|---|---|
| [small CTC](https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-streaming-zipformer-small-ctc-zh-int8-2025-04-01.tar.bz2) | `b3b309f7ce4a737195fcc6963ea19b0653a7d3401580af5ae0d3e284cbb71f0b` |
| [Zipformer zh](https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-streaming-zipformer-zh-int8-2025-06-30.tar.bz2) | `5a2832047ea1f97dd0dc595b816c230c4bafad65cfc0341fa57517cadc50afd0` |
| [SenseVoice](https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17.tar.bz2) | `7d1efa2138a65b0b488df37f8b89e3d91a60676e416f515b952358d83dfd347e` |
| Qwen `model.safetensors` | `392e8d466d56100ada00eb82031fb854297fc9e389b7d303eba3af114e87bce2` |

本轮新增联调按保守台账累计预留合成音频 596.6 秒和至多 234 次推理，计入额外静音、取消和中断预留，均在本轮授权范围内。这里没有提供服务商账单，实际收费以控制台为准。
