# CLI 与 GUI 覆盖边界

本页依据当前命令分派与共享类型化偏好契约，说明 `aexus-margin` 与 `aexus-xmind` 双命令行入口的公开能力与覆盖边界。更多架构细节见 [Architecture.md](Architecture.md) 与 [XMIND_INTEGRATION.md](XMIND_INTEGRATION.md)。

3.9.7 将学习集的脑图、大纲、关系和边框命令接入原生工作簿。旧 ID、原生主题 ID 与唯一标题均可定位主题。`excerpt create-clip` 以毫秒记录起止时间，`excerpt export-clip` 导出可播放文件。安装验收见 [Xmind 集成记录](XMIND_INTEGRATION.md)。

3.9.8 的 `doc note` 支持定位源页、增加或修改文字和公式块、导入图片、添加和移除笔迹、切换显示方式及导出阅读布局。写命令可用 `--if-revision` 指定预期版本，撤销与重做会核对修改目标。图片与结构化笔记随所属学习集归档。

3.9.9 的 `doc note from-excerpt` 使用指定文档和学习集中的摘录。并发请求和重复打开复用同一纸面。删除摘录会保留独立笔记，撤销该次删除可恢复原关联。`reader tool extend-note` 选择专用工具，`reader.extended-note-mode` 和 `reader.extended-note-margin-width` 控制全局页边布局。

命令行脚本可调用 `aexus-margin`。若启动器已解析软链接，可用包内主程序的 `--cli` 显式进入命令行。后台宿主启动参数 `--headless --db <库> --sock <路径>` 使用指定资料库和套接字。

3.10.0 加入 `doc reorg` 和 `doc annotation`。前者支持目录批次、文字与区域选区、重复页、旧布局补入、重新排序及回源，后者覆盖七种 PDF 批注及图层与撤销。顺序列表使用从 1 开始的页号或 occurrence UUID，单独的 `--page` 使用从 0 开始的原页索引。

3.11.0 的 `versions save/list/preview/restore/delete` 支持独立文档和学习集。预览列出将增加、修改、删除的记录和附件，并给出 `currentDigest`。脚本可将它传给 `restore --if-current`，防止覆盖预览之后的新编辑。`versions auto on` 开启桌面端返回首页和空闲留档。`versions storage` 显示对象去重后的容量，`versions compact` 将可回收的数据库页还给文件系统。

`export pkg --doc <id>` 导出该文档的私人笔记，`--studyset <id>` 导出学习集。加 `--include-docs` 会带上原文和所属笔记本的历史，也可以用 `--include-history` 或 `--no-include-history` 单独控制历史。两种包均使用 `export import-pkg` 恢复。

3.12.0 的整库备份使用 `.aexusbackup` 文件包。`backup export --mode full|study-documents|notes-only|notes-and-history --out <包>` 记录资料库。`backup history` 按时间列举备份索引，`backup inspect <包>` 完整校验内容。使用 `backup restore <包> --to <新目录>` 恢复独立文库，也可用 `backup merge <包>` 复制导入或 `backup replace <包>` 替换当前库。三种恢复命令均支持 `--if-package`。合并返回旧 ID 与新 ID 的映射，替换返回保留的旧数据库路径。

`backup schedule --folder <目录> --frequency manual|hourly|6h|12h|daily|weekly` 设置本地计划，`backup now` 立即执行，`backup run-due` 仅在到期时执行。`backup session <数据库>` 返回该文库的 Margin 和 Xmind 套接字。新文库在独立进程打开后，`--db` 可解析到对应窗口，显式 `--sock` 仍可覆盖。

## 公开入口

公开的业务、诊断、实时自动化与界面命令包括 `library`、`doc`、`reader`、`folder`、`category`、`study`、`excerpt`、`mindmap`、`frame`、`link`、`outline`、`review`、`search`、`export`、`import`、`ui`、`app`、`undo`、`redo`、`undo-status`、`versions`、`backup`、`ui-snapshot`、`settings`、`bench`、`selftest`。`completion`、`help` 和 `version` 提供补全、帮助及版本信息。

## V16 集成的实时 GUI 自动化与遥测能力矩阵

| 领域 | CLI 入口 | 实时 IPC / 离线能力 |
| --- | --- | --- |
| 实时窗口与遥测 | `app status/ping/open/screenshot/list-controls/click/inspect/cursor/viewport`（及 `ui` 同名别名） | `MarginLiveTelemetryBridge`（支持 `--headless` 离屏 `.titled + .fullSizeContentView` 窗口注册 `registerHeadlessHostWindow`）+ AppKit `cacheDisplay` 全帧（`contentView.superview` 含交通灯栏与 Row 1）非侵入式后台截图；`list-controls` 枚举窗口内所有控件/SwiftUI AX 元素与 `nativePopUpButtonCount`；`click` 验证 `hitTest` 可点击性并派发真实点击（返回 `hitViewClass`、`frame`、`routeAfter`、`popoversOpen`）。 |
| 实时滚动与阅读控制 | `app scroll`、`reader scroll/viewport/crop/tabs-reorder/mode/tool/page/seek/history/epub-*` | 支持按 `delta`（原生点）/`fraction`/`page`/`chapter`/方向驱动当前阅读器自定义滚动钩子或真实 `NSScrollView` 视口，返回最新视口遥测（`source=renderer` 或 `nsScrollView`，无视口时为 `store`）。支持标签页重排与 SmartCrop 切换。 |
| 高亮 / 摘录与原子撤销重做 | `app highlight/recolor/delete-highlight`、`undo`、`redo`、`undo-status`（别名 `history`）、`excerpt create/color/delete/...` | 实时连接 GUI 时直接驱动 `MarginUndoManager.shared`（纯文档与学习集双模式均支持，返回堆栈与摘录/节点计数）；离线或 `--offline` 时使用 SQLite `app_settings` 持久化 CLI 事务撤销/重做栈（覆盖摘录、节点、批注、分组框、交叉链接与闪卡）。 |
| 学习集与脑图双向联动校验 | `study auto-add [id] [on\|off\|toggle]`、`study verify-linkage`、`mindmap verify-linkage`、`app verify-linkage`、`mindmap collapse/expand` | 严格校验文档摘录与脑图节点的双向引用完整性、反向对称性（含 `mergedExcerptIDs`）与颜色一致性，任何断裂/不对称/颜色漂移或空库无目标均返回 `ok: false` 与非零退出码；实时连接时同步汇报 `focusedNodeID`、`selectedNodeIDs`、`autoAddToMindMap`、`studyLinkMode` 与 `latestPulseJump` 脉冲定位状态。 |
| 文档书签与挖空复习 | `doc bookmarks <id>`、`doc bookmark <id> --page N [--remove]`、`review cloze-list` | 无副作用列举书签与全库/学习集/单文档挖空（Cloze）摘录（大小写不敏感匹配 `{{c`/`{{C` 且自动过滤回收站文档）。 |

JSON、JSONL、quiet、stdin 等全局格式能力不表示每个子命令接受同一种输入；用对应 `--help` 确认。错误参数返回非零，读取状态与执行操作的结果有明确区别。

## 共享的类型化偏好

当前目录共有 53 项，涵盖主题、阅读器（含 EPUB 排版与竖向双页）、学习集、摘录、脑图、研究浏览器与复习朗读偏好。`key`、明确的别名和 `storageKey` 映射同一个定义；数值范围、枚举及批量写入均经过统一验证。当前列表由 `aexus-margin settings list --json` 返回。

| 类别 | 数量 | canonical keys |
| --- | ---: | --- |
| theme | 1 | `theme` |
| reader | 27 | `reader.extended-note-mode`, `reader.extended-note-margin-width`, `reader.display-mode`, `reader.two-page-continuous`, `reader.hand-double-click-note`, `reader.tool-mode`, `reader.zoom`, `reader.preserve-image-colors`, `reader.shows-progress`, `reader.library-visible`, `reader.shows-tabs`, `reader.immersive`, `reader.shows-annotations`, `reader.brightness`, `reader.epub-font`, `reader.epub-font-size`, `reader.epub-line-spacing`, `reader.epub-paragraph-spacing`, `reader.epub-margin`, `reader.epub-justified`, `reader.navigator-visible`, `reader.navigator-tab`, `reader.inspector-visible`, `reader.pen-dock`, `reader.pen-width`, `reader.highlighter-width`, `reader.stroke-opacity` |
| study | 1 | `study.link-mode` |
| history | 1 | `history.auto-versions` |
| excerpt | 6 | `excerpt.color`, `excerpt.recall-mask`, `excerpt.fill-style`, `excerpt.continuous`, `excerpt.auto-horizontal-expand`, `excerpt.bind-ink-to-card` |
| map | 3 | `map.tool-mode`, `map.zoom`, `map.show-grid` |
| research | 10 | `research.browser.provider`, `research.browser.locked`, `research.browser.template.video`, `research.browser.template.dictionary`, `research.browser.template.text`, `research.browser.template.academic`, `research.browser.template.questions`, `research.browser.template.images`, `research.browser.template.translation`, `research.browser.template.pdf` |
| review | 4 | `review.algorithm`, `review.desired-retention`, `review.speech.speed`, `review.speech.language` |

阅读缩放的统一范围为 0.25–5；亮度为 0.25–1；学习分屏比例为 0.16–0.84。拒绝 NaN、无穷值及越界输入，不保留半批成功状态。

## 新增能力与真实行为

| 能力 | CLI 入口 | 行为与边界 |
| --- | --- | --- |
| 学习集合并/副本 | `study merge <id> <id>...`、`study clone <id>` | 新建目标学习集，保留来源；重新映射图节点、摘录、批注、分组、交叉链接、复习卡片与日志 ID。文档/媒体底层文件共享；结果明确报告省略的过期引用。 |
| 持久分类层级 | `category list/create/rename/move/delete` | 空分类持久保存；可设父类或移到根；默认删除提升子类，`--recursive` 删除分类分支及标签，保留内容。与文档文件夹独立。 |
| 阅读控制 | `reader mode/tool/page/seek/history/progress/immersive/annotations/brightness/zoom` | 数字页码从 0 开始；EPUB 数字表示章节，`next/prev/first/last` 使用当前原生排版的实际视口。`seek` 接受 0–1 或 0%–100% 的全书进度，必须由实际挂载阅读器消费。历史保存已访问的文档、页/章节、视口位置与 PDF 缩放。 |
| EPUB 排版 | `reader epub-font/epub-font-size/epub-line-spacing/epub-paragraph-spacing/epub-margin/epub-justified` | 五种字体族、10–40pt 字号、1–2.4 行距倍数、0–2 段距、16–100pt 页边距与两端对齐；GUI、CLI、持久偏好共用验证与回执。 |
| 阅读栏位 | `reader sidebar/inspector/library/tabs` | 导航有 toc/thumbnails/bookmarks/annotations/excerpts 五种；保存偏好与路由、沉浸状态下的实际可见性分别报告。 |
| 学习导航与联动 | `ui present/dismiss study-navigator`、`reader link-mode` | both/documentToMap/mapToDocument/none。自动联动只作用于实际可见布局，不擅自打开脑图或替换大纲；显式跳转仍允许导航。 |
| 研究文本 | `reader research` | 保留完整选中文本；相同文本的新请求仍有独立身份。打开研究栏不自动联网。 |
| 研究浏览器 | `reader browser search/back/forward/reload/stop/save-pdf` | queued/executed/failed 以实际消费者回执区分；无消费者不能报告成功。PDF 输出必须是显式绝对路径；网页回话生命周期不等于持久查询历史。 |
| PDF 虚拟目录 | `doc toc/toc-add/toc-rename/toc-delete/toc-indent/toc-outdent/toc-reset` | 稳定 ID、层级、有效空目录、共享解析和脑图导入；不改原 PDF。GUI 目录撤销有真实归属/事务一致性；CLI 不伪造 GUI 内存撤销栈。 |
| PDF 书页折叠 | `doc fold list/add/update/remove` | GUI 与 CLI 使用同一保存接口。页码从 1 开始，`--from` 和 `--to` 分别是首尾页距顶部的 0–1 比例。更新保留折叠 UUID。 |
| 折叠导出 | `doc fold export <doc-id> [fold-uuid] --out <file.pdf或file.png>` | 省略 fold UUID 时导出可见内容，指定 UUID 时单独导出该区域。`--studyset` 选择学习集批注，默认使用文档自己的笔记。PNG 分条写入，可用 `--scale` 调整倍率。 |
| 学习集 Xmind | `aexus-xmind study <id> [--db PATH] status` 或 `exec <命令>` | 工作簿保存在学习集 SQLite 中。命令支持 `@study` 文件别名，`--if-revision N` 可核对预期版本。PNG/SVG 的 `--root`、`--selected` 读取同一工作簿。 |
| 新建笔记本 | `doc notebook --title NAME --paper STYLE --pages N` | blank/dotted/grid/ruled；1–500 个真实 A4 PDF 页面；共享 GUI 工厂、标题、文件夹和分类。此命令创建独立笔记本。 |
| 文件名搜索 | `search --names` 及 doc/library 查询入口 | 标题/原文件名、空查询最近列表、Unicode 匹配、回收站排除；先应用作用域，再匹配和限量。 |
| 结构化全文搜索 | `search` 及 doc/library 全文入口 | 大写 AND/OR/二元 NOT、NEAR[/N]、括号、引号、file: 全局文件范围；参数绑定、明确解析错误。阅读查找/选中文本使用独立字面查询契约。 |
| 复习控制 | `review ui` | 到期、评分、来源、标签、颜色、星标、排序、搜索、单行/多选/选中卡片和原卡片等抽屉；回执绑定 requestID 与学习集。未消费仅报告 queued。 |
| 刷新已有卡片 | `review refresh` | 明确 study/deck/card 或 --all 范围；只更新已有题目内容，不生成、不复活已移除卡片，不重置调度字段/日志。 |
| PDF 导出 | `export pdf --pdf-mode flattened|editable|source` | 展平、可编辑标注、原文模式；严格页范围、空标注集合错误、输出不得覆盖来源。完整 source 模式保留原始字节。 |
| OPKG | `export opkg` | 完整原生学习集与按范围筛选的 Anki 负载共存；空 Anki 子集不能使有效原生包被误删。 |
| 托管副本导入与直接删除 | `doc import <path>`、`doc delete <id> [--permanent\|--direct]`、`study delete <id> [--permanent\|--direct]` | 本地文件导入时自动复制到应用数据库专属 `ManagedDocuments` 目录（`filePath` 指向托管副本，`originalFilePath` 记录原路径）。默认删除移入回收站；`--permanent`/`--direct` 直接彻底删除（活文档与回收站均可），仅清理托管存储副本，绝不删除原本地文件。 |

未收到回执的切换操作不会通过离线后备路径再次取反。需要持久离线控制时显式使用 `--persisted`；它不代表已有窗口已经消费该更新。

## V15 目标选择与统计一致性

- 文档、学习集、文件夹、摘录和脑图节点优先匹配完整 ID；标题与缩短 ID 仅在唯一命中时生效。重复标题或歧义前缀返回非零，不能任意修改第一条记录；ID 与前缀大小写不敏感。
- 缺值或空值的 `--doc` / `--studyset` 不再被当作未提供参数。显式作用域不接受回收站内的拥有者；无活动学习集且存在多个候选时必须明确指定。
- `folder move` 在文档、学习集与文件夹之间统一消歧；`--type doc|studyset|folder` 约束目标类型。禁止将文件夹移入自身或后代，避免形成不可达树。
- `library stats` / `library tags` 包含文档模式独立摘录与其标签，标注统计包含文档独立标注；复习卡片统计排除回收站学习集。没有有效持久活动学习集时不再把任意第一条记录冒充活动项。
- 目标选择与统计一致性回归由 `swift test` 完整覆盖。

## 仍然存在的覆盖边界

- 主库部分排序、筛选、展开状态及系统弹层仍是 GUI 局部状态；列表查询参数不等于改变当前窗口所有控件。
- 原生菜单、文件选择面板及弹窗定位不能由普通离屏内容图证明。`ui-snapshot catalog` 明确列出不支持像素捕获的原生呈现面。
- 三视图对照和学习页内嵌复习仍待验收。音视频时间锚点、手写图层、书页重组、折叠、附属笔记本和按笔记本保存的本地版本已有独立回归记录。
- 研究浏览器的具体外部网站可用性不等于本机请求/导航/PDF 合同通过；不会将无网络测试写成外部搜索验证。
- 宽泛的 1:1 UI、全部功能、所有输入管道、物理 120 Hz 或优于官方等结论均未由命令数量或离屏测量证明。

## 自动化验证

在隔离资料库与禁止激活策略下运行完整无头回归套件：

```bash
AEXUS_HEADLESS_TEST=1 AEXUS_CLI_BIN="$PWD/.build/debug/aexus-margin" swift test
```
