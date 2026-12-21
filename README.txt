着墨 1.3（构建 14）· 原生 macOS 漫画上色台

本仓库仅提供源码、构建脚本和应用自有资源，不包含模型权重、ONNX Runtime 二进制、漫画样本、密钥或安装包。安装 Apple Command Line Tools 后可先执行 ./build.sh dist/1.3 构建轻量版。要构建内置离线版，请自行准备有权使用的 Manga Colorization v2 FP16 模型和下述运行库；文件规格、来源及外部引擎安装步骤见 Resources/使用说明.txt。

内置离线个人版：Apple Silicon macOS 14+，最低版本由微软 arm64 动态库决定。首次启动默认本地，不需要 Python。构建时从自己有权使用的本机环境只取模型、动态库及许可，不复制虚拟环境。FP16 转换卡标 MIT，但原生成器未明确授权再分发，不能据此认定可向公众发布。参见 Resources/Model-Notice.txt。

  D="$HOME/Library/Application Support/Zhuomo/LocalAI"
  OFFLINE=1 MODEL_FILE="$D/manga.onnx" ORT_DIR="$D/.venv/lib/python3.13/site-packages/onnxruntime" ./build.sh dist/1.3-offline

也可将微软 PyPI 的 onnxruntime-1.32.0-cp313-cp313-macosx_14_0_arm64.whl（SHA-256 27bf5dad46355a8a435c9c4e1556464d99ca834ea44e0f452909712068b8821b）解压，ORT_DIR 指向其中 onnxruntime 目录。Tools/Embed.sh 校验实际动态库和许可摘要，默认获取微软 v1.21.0 稳定 C API 头文件（1.32 兼容 API 21），可设置 ORT_HEADER 指向该文件离线构建。输出 Zhuomo-Offline-Mac.zip，完整解压使用。与轻量版使用不同输出目录。独立辅助进程每次只推理一幅；主程序取消时终止该进程，不回退外部或云端。

离线版验证（使用至少七幅的测试书，替换下方原书绝对路径）：
  Q="$(mktemp -d)"
  mkdir -p "$Q/home/tmp" "$Q/输出"
  ditto -x -k dist/1.3-offline/Zhuomo-Offline-Mac.zip "$Q/移动 应用"
  codesign --verify --deep --strict "$Q/移动 应用/着墨.app"
  DEVELOPER_DIR=/Library/Developer/CommandLineTools xcrun swiftc -O Sources/{Book,ComicEPUB,Imaging,Copilot,ACP,Usage,Engines,Batch,ComicExport,ColorLibrary}.swift Tools/OfflineTest.swift -o "$Q/test"
  env -i HOME="$Q/home" CFFIXED_USER_HOME="$Q/home" TMPDIR="$Q/home/tmp/" PATH=/nonexistent "$Q/test" "$Q/移动 应用/着墨.app" "/路径/图片书.mobi" "$Q/输出"

本版沿用原 2.9 的应用标识、历史与彩稿目录。执行 ./build.sh dist/1.3 可单独打包轻量版保留旧版。单页点击即执行，批量在目录选择器中启动，不追加确认。Copilot 手动工具授权仍按页生效。

1.2：云端补画只处理当前页。PaperPage 以画面自身尺寸归一化选区，按已旋转的成品像素向内取整，先裁图再提交，返回图通过 Quartz 限定范围合成。候选图只在内存中，应用时原子更新彩稿索引。执行下方第六幅窗口测试后运行 "$OUT/着墨测试.app/Contents/MacOS/Zhuomo" --retouch "/路径/图片书.mobi" 6 "$OUT"，再运行 --restore。使用模拟 API 的纯色块检查边界，retouch.png 是提交前的真实框选界面，不代表生成效果。模拟 ACP 检查整页背景补画提示。

轻量版要求：Apple Silicon，macOS 13 或更新版本。使用 SwiftUI、AppKit、ImageIO 和 Core Image，不依赖浏览器、Electron 或常驻服务。轻量版本地 AI 模式需要单独准备 Python 环境和模型，见 Resources/使用说明.txt。

构建：安装 Apple Command Line Tools 后，在本目录执行 ./build.sh。脚本优先使用 /Library/Developer/CommandLineTools，不更改全局工具链。也可用 ./build.sh /指定输出目录。默认为 dist/着墨.app 和 dist/Zhuomo-Native-Mac.zip。本机 ad hoc 签名，无 Apple Developer ID 或公证。

使用：双击着墨.app。说明见 Resources/使用说明.txt 或菜单「着墨 → 使用说明」。Copilot 使用官方 CLI；OpenAI API 通过 URLSession 调用图像编辑接口；本地 AI 用 ONNX Runtime 推理。不会自动切换引擎、登录、下载模型或在打开漫画时提交。

2.9：自动保存目录 ~/Pictures/着墨，以原书规范路径及内容 SHA-256 区分来源。先写新成品和原彩稿，再原子替换单页索引。UI_TEST 只写测试输出目录下的 Pictures，不访问用户彩稿库。使用至少七幅的书完成下方第六幅窗口测试后，执行 "$OUT/着墨测试.app/Contents/MacOS/Zhuomo" --restore "/路径/图片书.mobi" 6 "$OUT" 以独立进程验证跨页恢复和重新成书。

1.1 重试：每页共用 3 次重试额度，退避 1、2、4 秒。仅处理提交前临时故障、明确未执行的短期限流及可恢复的本地操作。结果不明不重发。离线桥接测试覆盖第四次成功、上限、取消、鉴权错误、拦截和提交后断线；窗口测试覆盖直接上色、API 限流与余额不足、手动补页、成书和恢复。

2.7：「打开图片或漫画」直接打开单图原稿。当前书的单页成品缓存与批量 PNG 按页合并，或从「更多」独立选择旧彩图。用系统 /usr/bin/zip 生成固定版式 EPUB 3，不上传，临时空间约为成品的两倍。单图离线测试（需要本机模型和只含样图的目录）：构建下方测试应用后运行 "$OUT/着墨测试.app/Contents/MacOS/Zhuomo" --images "/路径/样图目录" 1 "$OUT"。

2.6：支持无保护的图片 EPUB、PDF、传统 MOBI 和单图。EPUB 通过系统 zlib 按需读取 ZIP 资源，按 OPF spine 和页面图片引用排列；PDF 用 Core Graphics 按页渲染。模型与画质参数默认折叠。图标可重新生成：
  ICON="$(mktemp -d)/Zhuomo.iconset"
  mkdir "$ICON"
  DEVELOPER_DIR=/Library/Developer/CommandLineTools xcrun swift Tools/Icon.swift "$ICON"
  iconutil -c icns "$ICON" -o Resources/Zhuomo.icns

2.5：Copilot 默认点击单页上色即提交，批量选定目录后按张数确认启动，均可能消耗 AI credits。每个任务独立限定选页，每幅仅响应一个已匹配的 image_generation 单次授权。可取消勾选恢复逐幅确认。离线测试覆盖自动与手动授权、并发、拒绝、重复、越界、取消和错误调用编号；window.png 展示默认选项。

可选原生窗口测试（不触发登录或云端生成）：在工程目录运行
  OUT="$(mktemp -d)"
  UI_TEST=1 ./build.sh "$OUT"
  "$OUT/着墨测试.app/Contents/MacOS/Zhuomo" "/路径/图片书.mobi" "/路径/对应彩稿.png" 6 "$OUT"
其中 6 为阅读图序号，从 1 开始。测试需要至少五幅不同图片的 MOBI、EPUB 或 PDF、方向和比例相符的彩稿与登录的 macOS 图形桌面。使用正常漫画单页尺寸；测试会检查双倍输出、旋转、原始彩稿保存、对比与放大。请使用专用空目录，测试生成图片不会加入正式包。

2.3：Tools/EngineTest.swift 用 URLProtocol 拦截合成图 API 请求，检查质量、令牌、限流、取消和历史；模拟 CLI 测试并发上限、乱序完成、逐页统计、取消和失败。若默认 LocalAI 目录已准备好，会用指定页实际运行本机模型并输出 offline.png 和 engines.png；否则明确跳过此项。测试程序中的 API 请求不连接 OpenAI。

2.2：多页书可选择「批量 / 全本」，按阅读图序号顺序生成 PNG。窗口测试增加了选页校验、全本队列遇错停止、处理中取消、文件冲突及用量检查。batch.png 为离线模拟任务的窗口截图，不会上传。

离线 CLI 桥接测试（仅运行临时模拟程序，不会调用真实账号）：
  OUT="$(mktemp -d)"
  DEVELOPER_DIR=/Library/Developer/CommandLineTools xcrun swiftc Tools/MockACP.swift -o "$OUT/mock-acp"
  DEVELOPER_DIR=/Library/Developer/CommandLineTools xcrun swiftc Sources/{Book,ComicEPUB,Imaging,Copilot,ACP,Usage}.swift Tools/BridgeTest.swift -o "$OUT/check"
  "$OUT/check"

2.4：Copilot 改为官方 ACP stdio，每页一次独立授权。真实 CLI 仅检查初始化、空会话模型和关闭；授权、PNG 返回和用量以模拟服务验证，未进行收费生图。窗口测试的 permission.png、progress.png 和 usage.png 使用模拟请求与独立记录。classic.png 与 single.png 对比同一彩稿的旧版与漫画线稿效果，测试还核对单页与批量成品一致性。
