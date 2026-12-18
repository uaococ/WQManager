# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses
semantic versioning once it reaches 1.0.

## [0.7.1] — 2026-12-10

Version 0.7.1, build 10.

### uaococ fork 修改（版本号跟随官方，构建号为 0.7.1-日期.构建号）

#### 新增

- 图标订阅源：设置里手动添加多条源链接，按顺序精确匹配 Bundle ID（SideStore 只剥 Team 后缀，hotd0g 按名称）；冷启动、首页刷新自动更新，设置页可手动刷新并清旧图标。
- 沙盒 Token（blobswap）：粘贴导入、按实际 Token 路径显示覆盖、可追加、失效可清除、清除释放权限。


- 共享容器浏览页加入文件操作：复制、剪切、粘贴（单选和多选）、重命名、新建文件夹。同名冲突时先问覆盖 / 保留两份 / 跳过，不静默覆盖；覆盖先把新内容完整复制到暂存位置再替换，移动在复制成功后才删源文件，失败不丢源文件。写入仍只在可清理容器开放，只读容器只能复制暂存。

#### 变更

- 文件列表：无访问权限的文件/文件夹灰显、带锁图标并标注「无访问权限」；长文件名换行完整显示。
- 首页：bundle id 过长时中间缩减、大小胶囊完整显示；「备份」小方块换成「前往路径」；空间变化只显示大小数字；工具按钮不再有最近变大红点；底栏不再收缩。
- App 详情框默认 75% 高，选项统一为横条样式一行两个；删完整备份与重复的复制 Bundle ID 入口。
- 设置页删「关于」整组与版本页脚。
- App 容器顶栏按钮连成紧凑胶囊组（选择/搜索/新建文件夹/刷新，粘贴有待粘贴时在最前），单层背景，新增当前文件夹搜索，新建文件夹点一下直接建。
- 删除空间透镜气泡模式，只留文件夹列表，入口改名「文件浏览」，回收站改名「回收站」；「备份这个目录」随气泡一并删除。
- 文件浏览固定文件夹在前、文件在后，各自 A-Z；文件排序设置和顶栏排序按钮删除。
- 删文件不再弹确认和结果大框，直接移入回收站，顶部小气泡提示「已移入回收站」（共享容器浏览页同样）。
- 首页「前往路径」方块去掉彩色渐变改白色；bundle id 能完整显示就完整显示，只在挤到大小胶囊时才中间缩减。
- 首页大小胶囊恢复固定长度、每行一样宽，bundle id 在剩余空位显示。
- 文件浏览滑动/长按/多选的「分享」改「导出」：先复制到自己沙盒，再弹系统文件保存界面（分享菜单读不了别的 App 容器会空白）；预览页同样。
- 文件浏览文件图标加深颜色（默认文件色原为近白色，看不见）。
- 路径复制按钮缩小并贴在路径末尾旁；点路径里哪个文件夹名字直接跳到那个文件夹，不再弹「跳到」框。
- 设置精简：语言（固定简体中文）、操作记录行、安全说明、文件排序删除；备份页排序删除固定按 App，右上角搜索+三点菜单；首页右上角只剩搜索，刷新按钮与三条杠（排序/筛选）删除，列表固定扫描顺序，下拉刷新并更新图标源；清理页右上角刷新删除保留下拉刷新；App共享容器页右上角刷新（连同转圈动画）与导出按钮删除，保留下拉刷新。
- 文件浏览顶栏按钮间距加大。
- 首页大数字后的空间变化图标与红字改基线对齐，与大数字底部平行；点大数字直接进大文件。
- 首页右上角「…」工具按钮与弹框删除；模块改一行三个共六个：App共享容器、搜索文件、前往路径 / 系统共享容器、系统数据、批量备份。
- 大文件页删上方总量块图与「大文件/重复候选」标签栏，只显示从大到小排列的前 50 个文件，列表改回收站式三行卡片、大小在最右。

#### 删除（2026-12-18）

- 删除全部多选 / 批量选择功能（含搜索文件页的多选）；单项长按菜单和左滑操作保留。搜索文件页保留（无多选），首页点数据总量数字进入搜索文件。
- 删除「前往路径」和「常用路径」模块及页面。
- 删除「大文件」页面；工具页原大文件入口改为搜索文件入口。
- 删除文件列表的只读 / 无访问锁形与铅笔图标，文字标记保留。
- 删除「无法确认 App 是否已关闭」提示（搜索删除、文件浏览删除、回收站还原三处）；确认 App 正在运行时仍拦截。

#### 修复

- 同一个 bundle id 先后安装过两个不同的 App 时，列表和搜索显示的还是最早安装的那个旧名字。LaunchServices 数据库保留旧安装的记录，现在优先选当前还存在的那条记录（bundle 路径还在的优先，其次数据容器还在的），名字和 bundle 路径取自同一条记录。



更快！更安全！更丝滑！

0.7.1 加入备份加密，扫描大幅提速，设置页重新分组。

### 备份加密

- 备份默认加密，只有这台手机能打开；选择不加密需要多确认几步。
- 多一道保护：可开启「打开加密备份前验证」：面容 ID、触控 ID 或锁屏密码。
- 加密备份支持浏览、预览、找回单个文件、对比和校验。
- 未加密的旧备份可以改为加密。
- 批量备份开始前选择一次是否加密。

### 恢复密码

- 密钥丢失后（换签名重装、钥匙串被清空、换手机），用恢复密码找回加密备份。
- 第一份加密备份完成后提示设置，可在设置 › 备份加密里修改或移除。

### 导出与 Wi‑Fi 迁移

- 导出时可设密码，导入时输入；密码错误不会导入任何内容。
- Wi‑Fi 迁移全程加密，密钥在二维码里，只有扫码的手机能解开。
- 录屏、投屏时隐藏二维码，截屏后提醒不要外传。

### 备份存储

- 备份固定放在 App 自己的文件夹，不在「文件」App 里显示，也不进 iCloud 和电脑备份。
- 从 0.7.0 升级时自动迁移原有的备份、回收站和记录。

### 备份与恢复

- 备份和恢复各改为一张流程面板，分步显示进度。
- 每个 App 的备份按时间线排列，新增备份详情页。
- 恢复前完整核对备份，失败时可退回恢复前的数据。
- 批量备份的进度与结果页改版。
- 备份时数据持续变化，会提示检查 App 是否仍在运行。

### 性能

- 首页扫描：大幅提升。
- 大文件首次打开：大幅提升。
- 再次打开和搜文件：大幅提升。

### 设置

- 设置分为备份、安全、应用、存储与清理、关于五组。
- 新增「备份加密」页：密钥状态、打开前验证、恢复密码、重置密钥。
- 「App 索引」与清除合并为一行；「检测更新」改为版本号旁的按钮。

### 其他

- 清理页的「全选」与「清空选择」合并为一个开关。
- 应用图标在各页面显示一致。

### 修复

- 修复了删除备份被打断时留下半截备份的问题。
- 修复了选 App 时滑动卡顿的问题。
- 修复了个别特殊文件导致整份备份失败的问题。
- 修复了文件名含韩文、日文或带重音字母时备份少文件、恢复被拒的问题。
- 修复了恢复快速备份时误报「目标 Library 在安全备份后发生变化」的问题。
- 修复了误报「1 个受限」的问题。
- 修复了首页工具按钮红点点开后不消失的问题。
- 修复了打开 App 时误弹「有操作正在进行」的问题。

### 升级须知

- Wi‑Fi 迁移要求两台手机都是 0.7.1 或更高版本。
- 升级后不要装回 0.7.0：旧版打不开加密备份，也找不到新的备份位置。
- 删除 WQManager 会同时删除备份；换手机请用 Wi‑Fi 迁移或带密码导出。
- 恢复密码和导出密码无法找回。

### 开发者

- 加密使用系统算法库（AES‑256‑GCM、HKDF、PBKDF2）；密钥、备份格式与恢复流程见 `docs/BACKUP_ENCRYPTION_PLAN.md`。
- 扫描改为批量读取，大文件与搜文件共用文件清单，见 `docs/SCAN_INDEX_PLAN.md`。
- 备份、恢复日志、回收站移到 `Library/Application Support/WQManager`。
- 样例数据改用泛指名称与 `com.example.*` 包名。
- 单元测试 46 个程序，界面测试 58 个用例；验证情况见 `docs/RELEASE_0.7.1.md`。
## [0.7.0] — 2026-12-08

Version 0.7.0, build 9. 0.7.0 全面重做了界面，接通了备份与记录的流程，并让恢复、回收站和
备份更安全、更可靠。

### 首页

- 顶部总览卡显示所有 App 的数据占用和 iPhone 已用空间，下方是「空间变化」「备份」两张小卡
  和工具入口。
- 轻点某个 App，操作面板会从底部弹出；面板上的「当前情况」显示 7 天变化、备份、缓存和
  回收站（回收站为空时显示数据大小），轻点任一格即可跳到对应页面。
- 列表新增多种排序方式；搜索时顶部卡片会自动收起，结果不再被键盘挡住。
- 备份、恢复、清理完成后只刷新受影响的 App，不再重扫整台设备。
- 名称较短的 App 现在显示真实名称。之前这类名称在系统 App 数据库里的存放方式没有被
  识别，部分 App 只能显示 Bundle ID。
- iOS 26 上，Apple 自带 App 改用系统渲染好的图标，不再只剩底色和玻璃层；之前缓存的残缺
  图标会被清掉。
- 图标加载时显示占位闪光，加载完成后弹入，不再先闪一下首字母。

### 工具

- 新增工具页，空间变化、大文件、搜文件、批量备份和共享数据都集中在这里。
- 搜文件的匹配和排序改在后台进行，扫描时输入也不再卡顿。

### 备份

- 备份总览可按 App 或按时间查看，每个 App 都有自己的备份列表。
- 新增「新建备份」和「备份当前数据」，不必再先回首页找 App。
- 选择「校验备份内容」即可核对备份是否完好，每个版本都会显示最近一次校验的时间。
- 无法读取的备份会集中显示在「异常备份」里，并说明原因。
- 现在可以直接从备份页恢复：会先按 Bundle ID 找到设备上的 App，再进入恢复工作台。
- 快速备份不再包含 `Library/Caches`，与 Apple 自己的备份一致；完整备份和自定义备份不变。
  恢复一份快速备份后，App 的缓存为空，由 App 重新生成。
- 备份期间有文件发生变化时，会重新读取这些文件（最多 3 次），不再导致整次备份失败；仍在
  变化的文件会记在备份清单里。之前部分 App 在真机上一直备份失败，提示
  「Library 在复制过程中发生变化或复制不完整」。
- 目标 App 正在运行时不再备份。
- 批量备份改为排队依次进行；备份或导入完成后，会提示接下来可以做什么。
- 批量备份页会自己加载 App 图标，不再只有在应用页加载过的 App 才有图标。

### 清理

- 已选的空间会在圆环和底栏中实时显示。
- 确认清理改为长按，避免误触；清理时按 App 逐个显示进度。
- 清理完成后，可直接查看操作记录。
- 从操作面板进入时只清理当前这个 App；其他页面改动数据后，清理页会自动重新扫描。
- 正在运行的 App 会被跳过。
- 切到其他标签页时，清理和扫描会在后台继续，不会再中途停下并提示「清理已停止」。

### 记录与设置

- 轻点一条记录即可查看操作详情；向左轻扫可删除记录，或复制路径和错误信息。
- 记录页、设置页和同意页换上了新样式；同意页按条目分段，并可打开完整文档。
- 英文界面下，空间透镜的导出和删除记录不再显示中文。

### 安全

- 恢复、修复中断的恢复、重复文件清理、移入或移出回收站时，如果目标 App 正在运行，操作会
  被拒绝。
- 系统无法判断 App 是否在运行时，会先请你确认已关闭，确认后才继续。之前「无法判断」会被
  当成「没在运行」直接放行，或者直接拒绝。
- 从不确定由哪些 App 使用的共享容器中移出项目，也需要先确认；之前会直接放行。
- 每次移入回收站前都会重新核对容器身份、路径和文件本身，绝不以复制代替移动。
- 回收站在删除前会校验项目，删除失败时会给出提示。

### 其他优化

- 标签栏会随滚动缩小，再次轻点当前标签即可回到顶部。
- 修复了 iOS 26.5 上无法列出 App、名称显示乱码的问题：系统 App 数据库的记录格式变了，
  新增 `26.5` 布局后，测试设备上 1354 个容器路径全部对上。
- 修复了 iOS 26 上应用页和备份页放置搜索按钮时崩溃的问题。
- 分享收件箱和回收站现在使用签名中实际的 App Group；用其他 App Group 签名的旧版本留下的
  回收站内容会自动搬到新位置。
- 修复了操作记录、图标服务在多线程下可能导致崩溃的问题。
- 读屏不再念出大文件页的调试信息。
- 日期和大小统一跟随 App 内选择的语言：系统为中文、App 选英文时，部分日期之前仍显示中文；
  各页面的大小写法也统一了。
- 切换浅色、深色模式后，文档页、致谢页和清理确认里的边框颜色会随之更新。
- 备份或恢复失败后点「访问能力」，会先切回发起操作的标签页，不再像没有反应一样。
- 从空间透镜返回上一页时，会立即停止后台测量。
- 修复了页面已经关闭时，在清空记录、空间透镜删除或共享容器移动的确认框里点「取消」
  可能导致崩溃的问题。

### 开发者相关

- 备份清单新增 `ExcludedPaths`（快速备份没有包含的目录）和 `ChangedDuringBackup` /
  `ChangedDuringBackupCount`（备份期间一直在变化的文件），旧版本读取时会忽略它们。
- 访问与扫描日志只输出到 stderr，带控制台启动（Xcode、`devicectl --console`）时可以直接
  看到；不再在内存里无限累积，也不落盘。
- 删除约 1100 行没有调用方的代码、56 条无用文案、重复的 `Resources/LICENSE`，以及 Xcode
  模板留下的 `Main.storyboard` 与 `ViewController`。
- 字体、底色、分割线、标签的重复实现合并到 `WQMTheme`；首页、清理页拆出独立的视图文件。
  圆形图标底座和胶囊按钮也改用 `WQMTheme` 里的共享函数，外观不变。
- 删除备份、清空记录、修复中断的恢复、空间透镜删除、共享容器移入回收站和恢复，六处
  二次确认改用同一个 `WQMTwoStepConfirmation`，文案和步骤不变。
- 新增 `WQMPerf` 扫描计时：只在 Debug 或以 `WQM_PERF=1` 编译的版本中生效，普通 Release
  中完全不编译，用法见 `docs/BUILDING.md`。
- UI 测试跟上 0.7.0 的界面，模拟器上 51 个用例全部通过；新增 LaunchServices 短名称和
  系统图标数据的单元测试。
- 修复 `tests/check_project.py` 把 `%% o` 误判为格式占位符的问题。
- 文档：README 截图换成 0.7.0 的九个页面（中英文），新增「0.7.0 新增内容」；安全说明、
  FAQ、`docs/ARCHITECTURE.md`、`docs/BUILDING.md` 更新到 0.7.0。

## [0.6.2] — 2026-12-01

Version 0.6.2, build 8. 新增恢复工作台、Wi‑Fi 分享与换机迁移。

### Added

- 恢复工作台：从「应用」里的某个 App 打开，按时间倒序列出它的备份，先校验
  备份内容，再列出恢复时会新增、替换、清空的目录。备份页也能直接进入，只是
  没有目标 App 时看不到与当前数据的差异。
- Wi‑Fi 分享：在「找回文件」里选中某个文件版本，生成二维码或链接，同一网络
  下的设备可直接下载；15 分钟失效，离开页面或切到后台立即停止。
- Wi‑Fi 迁移：备份操作菜单里的「Wi‑Fi 迁移」把整份备份打包成迁移包，新机扫
  码或粘贴迁移码接收，先核对 SHA-256，再校验清单与内容，最后进入恢复预检。
- 外部迁移码链接：系统相机扫到的 `wqmanager://receive` 链接会直接进入接收流
  程；只有通过 `WQMMigrationCode` 校验的链接才会被接受。
- 从照片识别迁移码：接收页新增入口，可从相册选截图或照片，用 Vision 找出其中
  的迁移码。识别只看二维码、只认通过 `WQMMigrationCode` 校验的内容；超过
  40 MB 的照片直接拒绝，超大图先降到 2400 像素再识别，不会一次性解码原图。

### Fixed

- `WQMReleaseVersion` 回到跟随 `MARKETING_VERSION`。build 7 的发布包里它还是
  `0.5.0`，导致检查更新时把 0.6.1 判成新版本。

### Changed

- 版本号前进到 0.6.2（build 8）。

## [0.6.1] — 2026-11-29

### Added
- 共享容器列出全机的 App Group：每个容器带真实标识符与大小，测试设备 244 个。归属仍只对本构建验证。
- 任意可读的共享容器都能清理，别人的容器先提示共用情况再移入回收站；长按单项可直接移到回收站。

### Fixed
- 编辑态第一行的勾选圆圈现在会显示，选中状态对 VoiceOver 可见。

### Changed
- 发布包改用 ldid 签名并携带 App Group，bundle id 保持 `mumu.pduola.WQManager`。

## [0.6.0] — 2026-11-28

Version 0.6.0, build 6. Adds shared-container cleanup — the second half of
issue #4 — on top of the 0.5.1 overview.

### Added

- Clean up the shared App Group this build owns: select files or folders in the
  container, review what moves, and send them to the recycle bin instead of
  unlinking them. Restore from Settings › Recycle Bin; every move is recorded.
  Other containers stay read-only, because their membership cannot be proven.

### Changed

- The storage trend chart now colours each segment by direction: growth in red,
  shrinkage in green. It prints the newest size and the latest comparable delta,
  keeps flat series off the edges, and thins long histories instead of packing
  samples together.
- The shared-container overview says when this build carries no App Group
  entitlement, instead of showing "0 containers" as if the device had none.

### Fixed

- A scan-history entry with an unreadable date can no longer empty the whole
  history: out-of-range samples are skipped on load and rejected on record.

## [0.5.1] — 2026-11-28

Version 0.5.1, build 5. The build number stays monotonic across the 0.5 line,
so installing this over build 4 is an update rather than a downgrade.

### Added

- Read-only overview of shared (App Group) and extension containers, split by
  evidence: verified, name-only, unknown, extensions. One row per container
  identity; browsing and selection export only.
- Directory snapshots: record a metadata-only snapshot per app, compare the
  newest two for folder growth, and open Space Lens at the folder.

### Fixed

- The Apps index scan keeps running when you switch tabs or open a detail page,
  and hands the progress banner back so it no longer hovers over another screen
  or blocks an operation started there.
- The structured-file inspector picks the format from the file header, cancel
  actually stops a working copy, and a page past the end reports the last page.
- Storage details show the newest measured size and break the trend at coverage
  changes instead of reporting them as growth.

## [0.5.0] — 2026-11-18

The app and share extension display version **0.5**, build **1**. The internal
release revision and Git tag are 0.5.0 / v0.5.0.

### Added

- Global file search across accessible apps: streamed scan results, file
  name/relative path/app name matching, type and minimum-size filters,
  path/size/newest sorting, in-place previews and jump-to-containing-folder.
- Space changes can compare the previous scan or the last 7/30 days, with a
  growth ranking, known-total/net-change footer and an all-app trend chart.
  Per-app detail shows current size, previous-scan change and 7-day change.
- Large-file and duplicate audit with SHA-256 confirmation and per-app
  duplicate groups. Cleanup keeps at least one copy per app and moves files to
  the Space Lens bin.
- Export center: choose files across apps, filter by type, then share the
  staged folder or save it through the system document picker. Export history
  is recorded only after the destination completes or the user cancels.
- Space Lens bin entries can be restored to their original folder, removed
  individually, or emptied together.

### Changed

- The Apps tools menu now exposes storage changes, batch backup, file audit and
  global search in one place.
- Duplicate buckets are grouped by app and size; a duplicate in another app is
  never treated as a replacement. The cleanup screen refuses to select the last
  remaining copy of an app.
- Export staging is cleaned on cancel, failure, a missing window or share
  completion; abandoned `WQMDataExport-*` trees are removed by housekeeping.
- History shows a record left Running by a previous process as Interrupted
  instead of a permanent in-progress state.

### Fixed

- Static-analyzer warnings in `wq_drop_grant` (NSNumber pointer used as a
  boolean) and the Space Lens path list (`nil` name passed to `addObject:`).
- Space changes ranking footers no longer sit under the floating tab bar.
- Export history no longer records success merely because the share sheet was
  presented.
- Unused localization keys were removed; English and Simplified Chinese remain
  at parity.

## [0.4.4] — 2026-11-16

The app and share extension display version **0.4**, build **16**. The internal
release revision and Git tag are 0.4.4 / v0.4.4.

### Fixed

- History rows no longer squeeze the status badge: the badge keeps its intrinsic
  width and the secondary line yields instead, so states such as 成功/已回滚 stay
  readable at every text size. Secondary text is capped at two lines.
- The stale-index notice on 应用 now reads "… · 下拉可重试" and uses the warning
  colour, so a failed refresh is visible instead of a neutral caption.

### Changed

- 清理 hides the selection count and the quick-filter row when nothing is
  eligible, and the empty card can be tapped to scan again.
- 备份 timestamps read 今天/昨天/日期 plus the time, making backups of the same app
  easier to tell apart.
- Date formatters are cached per locale instead of being rebuilt for every row in
  记录 and 备份.

## [0.4.3] — 2026-11-16

The app and share extension display version **0.4**, build **15**. The internal
release revision and Git tag are 0.4.3 / v0.4.3.

### Added

- Progressive app-list snapshots during scanning and a single-app refresh action
  that rechecks container identity. Cancelled scans keep the previous index;
  refreshing one app does not create a whole-scan history sample.
- Persistent serial backup jobs with explicit restart/resume and quick/full scope
  confirmation. Jobs store identifiers instead of container paths and resolve
  current apps before execution. Backgrounding pauses subsequent jobs.
- Direct access diagnostics from app actions and backup/restore failure dialogs.
- Read-only binary/XML plist trees and SQLite table/schema browsing with 100-row
  pages, plus user-selected CSV export. SQLite opens only a private working copy
  of the database and WAL; changing files and active rollback journals are rejected.
- GitHub Actions configuration/localization checks, 22 portable test programs,
  simulator builds and five UI regression flows. Hosted Xcode 26 builds use an
  isolated compatibility project generated from the main project's settings.

### Changed

- File catalogs sort once; searches debounce for 180 ms and filter in the
  background with stale-result checks.
- Text/JSON reads and image decoding move off the main thread. Text previews show
  at most 64 KiB, images use thumbnails capped at 4096 pixels, and truncated-text
  footers no longer conflict with the preview's bottom constraint.
- UTF-8 truncation preserves complete characters; expanded JSON must fit the
  display limit. Full source files remain available through sharing.

### Limits

- Plists: 8 MiB, 200 tree items/page. Database + WAL: 512 MiB; close the source
  app first. Each displayed/exported value is bounded to 4 KiB; BLOBs show sizes.
  CSV is limited to 10,000 rows / 16 MiB and incomplete exports are removed.
- Background grace is controlled by iOS. An interrupted active job is backed up
  again on explicit resume. Physical-device access/signing validation is pending.

## [0.4.2] — 2026-11-16

The app and share extension display version **0.4**, build **14**. The release
revision remains 0.4.2 for tags and update detection.

### Added

- Settings → Access capabilities: runtime signing evidence, usable App Group,
  exact OS build, device/simulator environment and protected-data availability.
- On-demand checks of one indexed app: token failure stage, current container
  identity, directory open/list results and bounded file-read samples for
  Documents, Library and tmp. Results include actionable failure explanations.
- User-initiated redacted JSON reports without app names, bundle IDs, paths,
  tokens, raw logs or file contents. Untested categories and write access remain
  explicit; no full-disk scan or target mutation is used for diagnostics.

### Changed

- Keep the visible version at 0.4 while increasing the build number. Compare
  the internal release revision when checking for updates.

## [0.4.1] — 2026-11-16

### Fixed

- Complete nullability contracts in the shared backup helpers, including optional
  output pointers and signatures that can fail.
- Use a typed implementation for the process-service lookup instead of
  `performSelector:`, and pass a measurement result for a missing Space Lens path.
- Keep the deletion menu action typed during construction and show a trash icon
  for file-deletion history records.
- Observe Space Lens appearance changes with trait registrations and let the
  image renderer choose its display scale without the deprecated main-screen API.

## [0.4.0] — 2026-11-15

### Added

- Storage changes: keep the last 60 scan snapshots, rank app growth, and show
  per-app history with a trend line. Unknown measurements and changed container
  identities break a series instead of producing misleading deltas.
- Find files: bounded, cancellable metadata indexing inside one app, size ranking,
  filename/path search, extension/minimum-size filters, previews and a direct
  jump to the containing folder in Space Lens. Partial scans are labeled.
- Batch backups: select apps, run quick/full backups sequentially, inspect results,
  retry failed items, and stop pending jobs after the active backup completes.
- Backup notes and important-backup protection, preserved through export/import.
  Protected backups are excluded from automatic retention and manual deletion
  until protection is explicitly removed.
- Browse backup contents and compare same-app, same-scope backups. Metadata
  comparison is the default; optional SHA-256 comparison reads equal-sized file
  contents. Incomplete scans do not produce a complete comparison result.
- Custom backups: select up to 128 directories inside Documents, Library or tmp.
  Format 3 records the exact requested paths; restore and automatic safety backup
  use that same scope, preserving unselected siblings. Format 2 stays readable.
- WQ extension research plan: capability diagnostics, read-only App Groups and
  extension-container overview, structured-file inspection and directory changes.

### Changed

- App action sheet scrolls to accommodate the additional tools and large text.
- New directory reads share the operation gate with mutations. An old banner
  dismissal no longer hides a newly started operation.
- Custom retention groups include the directory selection, keeping unrelated
  custom selections independent. Backup metadata writes are atomic and synced.

### Validation

- Added portable tests for scan history, file catalogs, serial queues, custom
  selection validation and real backup/restore services with an injected access
  bridge, including low-load restore, export/import and failure rollback.
- Container authorization, signing and power-loss behavior still need supported
  physical-device validation. The next-step plan records these gates.

## [0.3.2] — 2026-11-13

### Added

- Apps: filter by size (large / medium / small / unknown) and by source (system /
  third-party), sort by scan order, name, or size. Filters and sort survive a
  relaunch, every menu checks the active option, and a search or filter with no
  match gets its own empty state.
- Apps and Backups: search also matches pinyin initials, so `zp` finds 照片.
- Backups: grouped per app (newest group first) with per-group totals and a
  search field. An optional retention policy (keep all / 1 / 3 / 5 / 10 per app
  and scope) runs at launch and on demand, never touches automatic safety
  backups, and reports how many old backups it removed.
- History: export every record as CSV, and show each status as a badge on the
  trailing edge of the row.
- Space Lens: browse an app container one level at a time as a bubble map whose
  area follows size. Drill into folder bubbles, tap a file bubble for a preview,
  jump anywhere through the breadcrumb, and switch to a precise list.
- Space Lens: bubbles are transparent rings of light with a type icon — folders,
  databases, videos, images, archives, documents — and the tint follows the
  interface style.
- Space Lens: select several items to export or delete, swipe a list row to
  delete one, or long-press a bubble for preview, share, copy path or delete.
  Deletions ask for scope acknowledgement, land in a bin, and are recorded.
- Space Lens: a file preview — pinch-zoom images, pretty-printed JSON,
  monospaced text up to 2 MB, inline video and audio, and a 4 KB hex dump for
  everything else, readable at full speed even for a multi-gigabyte file.
- Space Lens: a bin under Settings → 数据 that lists every deleted session with
  when and where it came from, restores items to their original folder (a
  same-name file is never overwritten), removes single items, or empties it.

### Fixed

- Space Lens: the back gesture walks the container path one level per swipe and
  only leaves the map at the container root; file bubbles no longer show the
  internal `file:` prefix.
- Restore picker popover is anchored to the table instead of the navigation bar,
  which now holds the filter buttons.

## [0.3.1] — 2026-11-12

- Storage panel: inspect and clean invalid or interrupted backups and temp files.
- Keep only the newest automatic safety backup per app.
- Clean up staging left behind by shared imports.

## [0.3.0] — 2026-11-12

### Added

- Low-load profile (Standard / Automatic / Low-load); Automatic follows thermal
  pressure, Low-load always runs slower and cooler.
- Long operations move into a top capsule; tap to expand, keep using the app.
- The app action sheet blurs the screen behind it.
- Telegram channel link in Settings → About.

### Changed

- Backup: 6 → 4 metadata passes. Restore: 6 → 5 full reads; Low-load: 3.
- Copying and hashing run in bounded batches with short pauses.

### Fixed

- Restore journals and backup manifests are fsync'd; corrupt journals block
  new restores.
- No invisible backup directory after a failed publish; stale temp files are
  cleaned at launch.
- Free-space check, delete protection for referenced backups, running-app check.

## [0.2.1] — 2026-11-11

### Added

- Settings → Check for Updates: reads the latest GitHub release and links to it,
  so users can see whether a newer build exists without leaving the app.
- Tab bar uses a dark-green highlight for the selected item.
- Scan diagnostics: `Documents/scan-diag-latest.log` records each app's
  `grant` / `label` / `measure` timings plus a watchdog line.

### Fixed

- Large scans no longer stall around the kernel sandbox-extension limit: each
  app's token is released right after measuring instead of being kept until the
  LRU evicts it.
- Scans no longer stall on a single huge or badly fragmented container: the
  quick pass budgets each tree (12,000 entries / 0.25 s) and deferred apps are
  measured afterwards with their own progress, so the app count keeps moving.
- The update check resolves `releases/latest` via its redirect, avoiding the
  unauthenticated GitHub API rate limit.

## [0.2.0] — 2026-11-11

### Fixed


- Remote icon lookups no longer treat network errors as a permanent "not on
  the store" result: transient failures get one retry, misses expire after
  24 hours, and requests are paced to avoid burst throttling. A late remote
  image can also no longer be overwritten by a letter fallback, and revisiting
  a fallback row reloads a previously downloaded icon from disk.

- The cleaner dashboard ring now re-resolves its colors when the interface
  style changes, so it stays visible in dark mode.

- Builds no longer fail on `Failed to write Objective-C generated asset symbols.`
  The project does not use the generated asset-symbol constants, so
  `ASSETCATALOG_COMPILER_GENERATE_ASSET_SYMBOLS` is now `NO` (Xcode's actool was
  denied writing `GeneratedAssetSymbols.h` into DerivedData on this machine).

- The share extension now asks the system to open WQManager after a successful
  import (responder-chain fallback when `NSExtensionContext.openURL:` refuses).
  If the system still keeps the share sheet open, the queued file is imported
  automatically the next time WQManager becomes active.

- Cleaner rows no longer clip text at large Dynamic Type sizes; every row uses
  intrinsic height and a `>= 52 pt` minimum.
- Dashboard progress ring no longer jitters when the selection changes.
- Cleaner drawers expand/collapse inside the table update transaction, so the
  app icon no longer jitters while the card resizes.

### Added

- Settings → About now links to the project on GitHub, with the star icon and a
  short "give it a star" line (0.2).

### Changed

- Version 0.2 (build 2).
- Cleaner list redesigned after the iOS 26 "storage" pattern: big selection
  circle, app icon, title + subtitle, right-aligned size, chevron, and a
  per-app drawer with `Library/Caches` / `tmp` as selectable sub-rows.
- Primary cleaner action shows the selected byte total: "Clean selected X".
- History records are grouped by day and operation type; groups collapse into a
  single card and expand on tap. Added "Expand all / Collapse all groups".
- Removed the sparkle emoji from the cleaner button and tab bar icons.
- New tab bar glyphs for Apps and Clean, plus a dedicated scan glyph for the
  loading state.
- Third-party credits are now an in-app screen with author avatars and links.

## [0.1.0] — 2026-11-11

First public source release.

### Added

- App data overview: container enumeration, sizes, identity status, display
  names from Launch Services.
- Quick and full app-data backups with staged publication and content hashes.
- Validated backup browser and `.wqbackup` export/import through the share
  extension and Files.
- Same-bundle-ID restore with automatic safety backup, recovery journal,
  post-write hash verification, rollback and crash recovery hints.
- Per-app cache cleaner for `Library/Caches` and `tmp`, with per-directory
  selection, container identity re-checks and cancellation.
- Two-stage confirmation for destructive actions; the typed stage can be
  disabled in Settings.
- Operation history with grouping by day and operation type.
- Icon resolver with local sources, generic-placeholder detection, App Store
  artwork fallback and disk cache.
- Localized interface (Simplified Chinese and English), legal gate, safety
  documentation, third-party credits with author avatars.
- Portable safety, backup store, operation store and archive tests runnable
  with `bash tests/run_tests.sh`.
