# Transcribe 2 / Nano ASR evaluation and integration plan
日期：2026-12-14 | 状态：提案，尚未实现或实测 | 基线：v3.3.0，实际实验须记录 master SHA
目标：提高德/中/英实时双语字幕质量、降低 CPU/内存需求，同时保持现有功能和隐私边界。候选 v3.4 功能，不预先承诺版本或默认切换。

## 1. 上游与假设
- 官方 2B：https://huggingface.co/CohereLabs/cohere-transcribe-2.0
- 官方 450M：https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano
- MLX 社区转换：https://huggingface.co/mlx-community/cohere-transcribe-2.0-nano-8bit
- GGUF CPU/Metal/CUDA 候选：https://huggingface.co/cstr/cohere-transcribe-2.0-nano-GGUF
- Forced aligner：https://github.com/QwenLM/Qwen3-ASR
模型为 Apache-2.0；各运行时、转换权重及传递依赖另行审计。记录确切 revision、hash、运行时版本、量化及许可证；社区转换不等于官方支持。优先官方 Transformers 作为正确性参考，再比较 MLX/GGUF。不得把离线吞吐当成流式延迟；Transcribe 2 非原生流式，短音频语言检测也需要单独验证。外部榜单不作为本项目验收证据。

## 2. 现有边界和最小改动
已检查 docs/STRUCTURE.md、CLAUDE.md、asr/backends.py、asr/streaming_asr.py、node/engines.py、version.py。
- 当前 asr/backends.py 是 Whisper 专用 factory；OnlineASRProcessor/HypothesisBuffer 依赖逐词时间、连续两次前缀一致及已提交文本不可变。不要伪造 Whisper logprob、no_speech_prob 或真实词时间戳，也不要把非流式输出直接塞进去。
- 首选 node/engines.py 的 AsrEngine：load(), transcribe(float32 16kHz mono, language) -> list[Utterance(start,end,text)], info()。复用 node/segmenter.py、worker.py、remote/router.py、line_store.py 和现有客户端协议。检查引擎注册、节点能力宣告、负载、取消及恢复；不新增外部出网路径。
- 先在实验脚本/节点实现薄适配器，再评估 desktop 本机 VAD 分段后端；实时草稿继续现有系统识别/Whisper，Transcribe 分段结果在允许的精修窗口内替换。句子已提交/归档后保持现有不变量；纠正只能走明确的 revision 事件，不重写历史。共享翻译队列、语言策略和时间轴，不重复翻译相同 final。
- 可选引擎候选名 transcribe2 / transcribe2-nano（最终配置按现有代码约定）；默认不变，显式 opt-in；依赖隔离安装、延迟导入、离线缓存、模型加载失败回退现有后端，实际来源必须可见。不得把实验依赖加进所有平台的默认安装包。保留 SenseVoice、Groq、系统 ASR、Whisper、节点三档路由。
- VAD 分段策略候选：短窗 1/2/4 秒、静音终点 300/600/900 ms、长句上限 6/10/15 秒、重叠 0/250/500 ms；先固定基线，再小规模逐项 A/B；时间用客户端采样时钟，不能用推理完成时间。空段不识别，长句有界，队列拥塞不静默丢字，取消/停止有界。
- 离线 offline.py 路径可以独立受益：缓存键必须含模型、revision、精度、语言、切片参数和纠错/对齐版本；旧缓存不可错误复用。先生成原始 SRT，再可选语义校正和强制对齐；不堵实时路径。
- 对齐区分 native/forced/estimated/unavailable。无真实词级时间戳时可保留句级，不将字符插值标成真实词级。Qwen3-ForcedAligner-0.6B 按上游语言和时长限制切段；修订文本需重新对齐或标记不可对齐，不能让对齐器替代 ASR。保留原始转录和纠正版本。
- 术语纠错：先确定性词典（德语复合词、缩写、人地名、数字单位），可选本地 LLM；只纠正有证据的拼写，不补写内容，不改变否定、金额、日期、姓名。低置信保留原文；单独评估错改率。无公司会议录音、客户资料或私人通话上传到公开仓库。

## 3. 测试准备（P0，先做，不改生产）
在独立 worktree/venv 中 fetch master、记录 SHA、设备/OS/CPU/GPU/RAM/驱动、Python、依赖 lock、模型 revision 与量化。不要覆盖日常配置或自动启动更新。Mac Apple Silicon 优先 MLX；Windows CUDA 和 CPU 强制分别运行；CPU 测试确保未调用 GPU。先下载权重再断网试运行；记录 cold/warm，禁止在正式计时过程中下载。验证默认安装完全不需要新模型。
复用 scripts/bench/ 现有准确率/延迟/混合验收脚本（先盘点具体 CLI，不能猜接口）。拟新增统一 runner 与 manifest schema，路径建议 scripts/bench/bench_asr_candidates.py、scripts/bench/fixtures/asr_eval_manifest.jsonl（后续实现，不是现有命令）。每条记录 id, audio_path, sha256, source, license, language, domain, duration_s, reference_text, optional reference_word_spans, critical_terms, split。真实音频和私有结果放 gitignored 本机路径；公开只提交授权样例/可复现下载说明、聚合指标、无敏感日志。固定 dev/test 拆分和文本归一化规则，盲测保留集不得调参。
样本计划：
- 最小 smoke：de/zh/en 各 3 段 5–30s（清晰/噪声/短句），外加静音、音乐、无效输入；人工校对。
- 正式：德语 30 分钟（新闻、对话、口音、术语）、中文 15 分钟、英语 15 分钟；公开 FLEURS 测试子集或自录授权样本；每语言至少 30 条、按长度/噪声/语速分层；混语额外 10 条；独立 60 分钟连续回放。不得把测试参考交给模型作为 prompt。
- 数字、否定、地名、姓名、单位与 HVAC/通用技术缩写至少 50 个目标实例；对齐用人工时间戳 10 段/语言起步，并记录标注误差。
- 同一音频、同一设备、相同翻译模型、同一输入采样时钟、固定语言；另跑自动语言切换。每候选先预热 1 次，再交错 A/B 至少 3 次；实时回放按原速喂音频，不得以离线 batch 代替。
- 记录现有 Whisper 默认档（Win faster-whisper / Mac MLX）、CPU small int8（实际档位）、Nano BF16/Q8/Q4（按可用性）、2B BF16/量化，Qwen3-ASR 可选；没有可运行实现就写 BLOCKED，不以理论值补数据。

## 4. 设备 / 顺序
| Lane | 候选 | 用途 |
| --- | --- | --- |
| A Apple Silicon M4 16GB | MLX Whisper Turbo vs Nano 8bit vs 2B 可用量化/原精度 | 首选节点，测 ASR 和完整翻译链 |
| B Apple Silicon M2 16GB | MLX Turbo vs Nano | 笔记本延迟、内存、热状态、可选功耗 |
| C Windows RTX 4070 | 原 Faster-Whisper Turbo vs 2B/Nano 官方或 CUDA 运行时 | 精度/显存/与 Ollama 共存 |
| D Windows CPU-only | Whisper small int8、系统字幕、Nano GGUF Q8/Q4 | 真正 8GB 级设备；没有实机就注明内存限制模拟不是实测 |
| E Android / iOS | 系统 ASR 基线；Nano 候选原生运行时或已有节点接口 | 先验证端侧 API/ABI、许可证、包大小、热和电池；不阻塞桌面 |

先 A/C 并行完成 smoke，再 A/B/C/D 正式 A/B；分段与完整链通过后才做移动端。本计划不修改正在运行的设备，不启动长跑或安装依赖。

## 5. 指标与预先冻结的提案门槛
全部是目标，不是实测成绩。保留每条样本原始/归一化文本（本地）、分项错误率和样本数；用总编辑距离/总参考词数计算 corpus WER/CER，报告配对 bootstrap CI（小样本不足则标记不确定）。德/英 WER，中文 CER；术语 exact match、数字/否定错改率单列。
| 指标 | 通过提案 |
| --- | --- |
| Nano 准确率 | de WER、en WER、zh CER 各不高于同设备现有后端 1 个百分点；否则仅在对应语言/硬件实验使用 |
| 2B 精修 | 德语 WER 相对降低至少 10%，其余语言不劣化超过 1 pp；无足够样本时不宣称胜出 |
| RTF | ASR-only warm 总推理时间/音频时长 <0.5（实时重复解码另计总计算）；同时实测在线处理不积压 |
| 实时延迟 | 首个草稿 P50/P95、句尾→final 原文、句尾→final 双语各自报告；final 双语 P95 目标 ≤2s；若未达且基线更慢，仅可实验发布，不自动设默认；不得较基线恶化 >10% |
| 资源 | 进程树峰值 RSS、系统内存压力/交换、GPU/统一内存、磁盘、CPU/GPU 利用率；Nano 在目标弱机 ASR 峰值 RSS 或耗时至少下降 25%，并测 ASR+翻译实际并存，不以权重大小代替 |
| 稳定性 | 连续 60 分钟，零崩溃、OOM、未授权网络访问、静默丢段、重复 final；队列有界，结束排空；长时间无持续积压 |
| 字幕时间 | 所有 0≤start≤end≤音频长度（容许预先声明的时钟舍入误差）、顺序正确；人工对齐 MAE/P95、覆盖率，比较 native 与 forced；不得隐瞒 estimated |
| 语义纠错 | 术语准确率提升；固定验收集不引入新的数字/否定/实体错误，报告所有错改；不通过即关闭 |

延迟用单调时钟和原始样本时钟关联，分解 capture/VAD/wait/infer/stabilize/translate/render；报告冷启动单列、p50/p95/p99、最大队列及截断/丢弃计数。每个 profile 的资源采样条件一致，Mac 统一内存不和独显 VRAM 简单相加。输出本地 JSONL/CSV 与 Markdown 聚合报告（建议 scripts/bench 输出到 gitignored 目录）。不要把 Groq 时延/额度与本机 RTF 混成一个指标。

## 6. 任务拆分 / 自动化与回归
- [ ] P0：冻结基线、fixture manifest、统一 runner、机器可读结果与一次 smoke；保存失败日志（脱敏），明确未运行项。
- [ ] P1：节点 adapter + fake engine 单测；空音频、浮点 NaN、超短/长音频、语言无效、排序、时间偏移、模型丢失/损坏、异常、timeout、OOM、退出释放。模型真实测试显式 opt-in，普通 CI 无网络、无需权重。
- [ ] P2：原速 replay 及在线 VAD、草稿/精修 A/B；跨段、重叠、长静音、音乐、重启、暂停、语言切换、客户端断线/重连、节点故障与恢复；exactly-once final ID、重复/漏词、翻译重排、背压与回放；协议兼容旧客户端。
- [ ] P3：桌面本机后端与资源降级，保持已有模式/默认行为，测试 config_local 与 installer/updater 兼容；Windows torch/Qt 导入顺序不变；Mac MLX 单线程约束先验证。
- [ ] P4：离线 SRT、术语纠错与对齐对照；检验缓存分离、重跑、原文保留及双语时间轴；对齐失败不影响普通 SRT。
- [ ] P5：移动端另开任务；先利用现有节点协议，不把新运行时强塞入 Swift/Android 包。
- [ ] P6：全量 pytest（按 CLAUDE.md / pyproject.toml）、独立 GUI harness、节点端到端验收、离线导出回归、Windows/macOS 实机证据。CI 只跑确定性测试；重模型在自有 runner 显式触发，模型 cache 固定 revision，公开 artifact 仅聚合/脱敏数据。
- [ ] P7：独立 review；仅当证据满足门槛才讨论默认切换、版本号与发布。若无法达标，保留 opt-in 或撤销，不降低指标来制造通过。

## 7. 交付与止损
每阶段小 commit / draft PR；不要直接 push master、自动合并或发 release。实验期间保持现有默认后端；每次提交附 baseline SHA、测试命令、实际 pass/fail/skip、实机环境、结果与局限。使用已有节点协议与授权网络；不扩大监听、不读取或提交 key、不上传音频/转录。失败时退回原后端并显示真实来源，关闭 feature flag 即恢复；不要求用户重装。单次重模型测试超时/资源异常立即停止该 lane，保留可诊断证据。任何平台无法验证必须标 NOT RUN/BLOCKED，不得以 mock、文献或其他机器结果冒充实机验收。
