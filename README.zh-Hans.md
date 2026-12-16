<h1 align="center">WQManager</h1>

<p align="center">
  <img src="docs/images/icon.png" width="120" alt="WQManager 图标">
</p>

<p align="center">
  <strong>一款面向 iOS 26+ 的开源 App 数据管理、备份与单应用缓存清理工具，无需越狱。</strong>
</p>

<p align="center">
  <a href="https://github.com/hseons/WQManager">github.com/hseons/WQManager</a>
  &nbsp;·&nbsp;
  <a href="https://github.com/hseons/WQManager"><img src="docs/images/star.svg" width="16" alt="star"> 给个 star 吧～</a>
</p>

<p align="center">
  <a href="README.md">English</a> ·
  <a href="SAFETY.md">安全说明</a> ·
  <a href="docs/ARCHITECTURE.md">架构</a> ·
  <a href="docs/BUILDING.md">构建</a> ·
  <a href="docs/FAQ.md">常见问题</a>
</p>

> WQManager 与 Apple 无关。iOS 的 App 数据天然隔离，本项目能工作完全依赖
> [worse_query](https://github.com/forcequitOS/worse_query) 公开的沙盒扩展技巧。
> 在存有重要数据的设备上使用前，请先读 [SAFETY.md](SAFETY.md) 与
> [DISCLAIMER.md](DISCLAIMER.md)。

> 遇到问题或有建议？欢迎到
> [GitHub Issues](https://github.com/hseons/WQManager/issues) 提出，反馈会帮助这个工具变得更安全、更好用。

## 能做什么

WQManager 围绕三条工作流设计：

1. **备份**：把某个 App 的数据目录（`Documents`、`Library`，可选 `tmp`）打包成
   可校验的 `.wqbackup` 备份包。
2. **恢复**：把备份写回同一个 App，写前自动做安全备份，带恢复日志、写后哈希
   校验和失败回滚。
3. **清理**：在「清理」页处理所选 App 的 `Library/Caches` 与 `tmp`，支持按目录
   单独勾选，清理前在确认面板里按住 1 秒确认。

所有数据都在本机处理，没有账号、没有统计、没有云端。

## 截图

0.7.1 界面的 iPhone 模拟器截图，使用示例数据。图片跟随 GitHub 的浅色或深色主题显示。

<table>
<tr>
<td align="center" width="33%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/screenshots/zh-Hans/home-dark.png"><img src="docs/images/screenshots/zh-Hans/home-light.png" width="240" alt="应用"></picture><br><sub>应用</sub></td>
<td align="center" width="33%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/screenshots/zh-Hans/tools-dark.png"><img src="docs/images/screenshots/zh-Hans/tools-light.png" width="240" alt="工具"></picture><br><sub>工具</sub></td>
<td align="center" width="33%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/screenshots/zh-Hans/space-changes-dark.png"><img src="docs/images/screenshots/zh-Hans/space-changes-light.png" width="240" alt="空间变化"></picture><br><sub>空间变化</sub></td>
</tr>
<tr>
<td align="center" width="33%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/screenshots/zh-Hans/space-changes-detail-dark.png"><img src="docs/images/screenshots/zh-Hans/space-changes-detail-light.png" width="240" alt="空间变化详情"></picture><br><sub>空间变化详情</sub></td>
<td align="center" width="33%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/screenshots/zh-Hans/large-files-dark.png"><img src="docs/images/screenshots/zh-Hans/large-files-light.png" width="240" alt="大文件"></picture><br><sub>大文件</sub></td>
<td align="center" width="33%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/screenshots/zh-Hans/file-search-dark.png"><img src="docs/images/screenshots/zh-Hans/file-search-light.png" width="240" alt="搜文件"></picture><br><sub>搜文件</sub></td>
</tr>
<tr>
<td align="center" width="33%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/screenshots/zh-Hans/file-search-results-dark.png"><img src="docs/images/screenshots/zh-Hans/file-search-results-light.png" width="240" alt="搜索结果"></picture><br><sub>搜索结果</sub></td>
<td align="center" width="33%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/screenshots/zh-Hans/batch-backup-dark.png"><img src="docs/images/screenshots/zh-Hans/batch-backup-light.png" width="240" alt="批量备份"></picture><br><sub>批量备份</sub></td>
<td align="center" width="33%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/screenshots/zh-Hans/shared-data-dark.png"><img src="docs/images/screenshots/zh-Hans/shared-data-light.png" width="240" alt="共享数据"></picture><br><sub>共享数据</sub></td>
</tr>
</table>

## 功能

### 应用总览

- 通过 App Group 容器查询枚举已安装 App 的数据容器，全程不读 App 包。
- 显示每个 App 的数据大小、容器身份状态和受限提示。
- 从 Launch Services 读取显示名称，内置常见系统 App 的名称兜底。
- 图标优先本地解析；识别 iOS 在拒绝请求时返回的灰色通用占位图；App Store
  应用回退到 iTunes Lookup 获取公开图标。详见
  [关于图标](#关于图标未越狱真机)。

### 备份

- 快速备份：`Documents` + `Library`，不含 `Library/Caches`（和 Apple 自己的备份一样）。
- 完整备份：额外包含 `Library/Caches` 与 `tmp`。
- 拷贝后逐项核对：每个文件和原件比较大小、修改时间、权限与类型。拷贝期间变了的
  文件会重新读取，最多 3 次；一直在变的会记在清单里，备份照常完成，保存最后一次
  读到的版本。
- 分阶段发布：先写临时目录并校验，成功后才移入备份仓库。
- 每个部分都有内容哈希；manifest 记录 App 名、Bundle ID、范围、iOS 版本、
  时间与各部分的哈希。
- 备份可导出为 `.wqbackup` 包，也可通过分享面板 / 文件 App 重新导入。
- 负载模式：设置里可选「标准 / 自动 / 低负载」。自动模式在机身发热时自动
  降速；三种模式都保留 SHA-256、安全备份与回滚。

### 恢复

- 两个入口都能真正恢复：「应用 → 恢复工作台」按 App 打开；备份页点某份备份、在操作菜单里选「恢复工作台」，会先按 Bundle ID 找到这台设备上当前的容器，再进入同一套流程。
- 选中版本后核对内容哈希，再查看哪些目录会新增、替换或清空；两边都要过「范围确认 → 输入 App 名称」两道确认才会写入。
- 恢复只写回同一个 App（同 Bundle ID），不会把数据搬到别的 App。
- 目标 App 必须已安装、已关闭、可访问且身份校验通过。看到在运行一律拒绝；系统
  无法判断是否在运行时，会先请你确认已关闭，确认后才写入。
- 写入前自动执行安全备份。
- 恢复日志、写后哈希校验、失败立即回滚，以及崩溃后的手动恢复入口。

### 备份存储

- 设置 › 备份存储：是否在「文件」App 中显示、是否进入 iCloud 与电脑备份（默认都不）。
- 备份是明文目录，拿到文件就能读。
- 旧版本做出的加密备份会显示为「不支持的旧格式」：不能恢复、浏览、校验、导出或迁移，只能删除。

### Wi‑Fi 分享

- 「备份 → 找回文件」里选择一个文件版本，再点「Wi‑Fi 分享」。接收设备可以在同一 Wi‑Fi 下扫码或用浏览器下载。
- 链接分享的是所选文件的临时副本，15 分钟后失效。离开分享页或切到后台会停止会话。使用受信任的网络，因为 HTTP 明文传输。

### Wi‑Fi 迁移

- 整包换机时，旧设备在任一备份的操作菜单选择「Wi‑Fi 迁移」。新设备进入「备份 → 导入备份 → 接收备份」，在 App 内扫码、从照片识别，或粘贴迁移码。
- 迁移内容以明文在局域网传输：请在信任的网络使用，只让接收的手机扫码。录屏、投屏时二维码会隐藏。
- 接收端先对照迁移码核对 SHA-256，再验证备份清单和目录内容。导入成功后进入恢复预检，写回仍需用户确认。迁移归档支持普通文件和目录。
- 相机不可用时可从相册选一张截图识别迁移码；只认二维码，链接或普通文字识别不了。

### 清理

- 只清理所选 App 数据容器内的 `Library/Caches` 与 `tmp`。
- 按 App、按目录（缓存 / 临时）单独勾选，圆环和底部的已选大小实时更新，旁边是清理按钮。
- 删除前再次核对容器身份。
- 确认面板列出要清理的 App、总量和风险，按住 1 秒才开始；按住可在设置里改为轻点。
- 支持中途取消，并写入操作记录。

### 空间透镜

- 以气泡图逐层浏览 App 容器：子项面积随大小变化，大目录一眼可见。
- 可下钻目录、通过面包屑跳转、预览文件，随时切回精确列表。
- 图片、JSON、文本、视频和音频原地预览；其他二进制格式退化为有上限的十六进制视图。
  文本最多显示 64 KiB，完整文件仍可分享。
- 多选导出或删除，侧滑删除单项，长按气泡可预览、分享、复制路径或删除。
- 删除进入「空间透镜回收站」，可还原到原目录、单独移除或全部清空。

### 文件工具

- 跨 App 的大文件与重复文件审计：类型筛选、SHA-256 重复确认、按 App 分组。
  重复清理会保证每个 App 至少保留一份，并移入回收站而不是直接删除。
- 导出中心：从任意 App 选择文件、按类型筛选，再通过分享面板或系统文件选择器导出。
  只有目标位置真正完成写入才记为成功；取消会清理临时目录。
- 全局文件搜索：一边扫描一边显示结果，可按文件名、相对路径或 App 名搜索；
  支持类型、最小大小筛选，按路径/大小/最新排序，原地预览或打开所在目录。
- 文件工具共用有上限的索引（每个 App 最多 50,000 个文件 / 100,000 个条目），
  默认排除 `Library/Caches` 与 `tmp`。

### 空间变化

- 可按「较上次 / 近 7 天 / 近 30 天」查看 App 增长排名，底部显示已知占用与合计变化，
  并提供全部 App 的合计趋势图。
- 详情显示当前大小、较上次变化、近 7 天变化以及保留的扫描历史。
- 最多保留 60 次扫描；容器更换或缺少有效测量后重新累计。增长值不是可清理空间。
- 详情页右上角「目录」先给出当前占用：实时列出容器里最大的 8 个文件夹
  （Library 展开一层），点一行直接进入空间透镜。这一屏不需要先做任何记录。
- 想知道「哪些文件夹最近变大了」，用右上角的「记录快照」：现在记一次，用一会儿
  App 再记一次（之后按钮变成「再记一次」），两次记录之间就会显示目录体积和文件增减。
  每个 App 保留最近 6 次，可点一份旧记录改用别的对比基准。快照只保存相对路径、
  大小和修改时间，不读文件内容。扫描完整时，即使目录索引超过保存上限，合计仍涵盖整次扫描。

### 记录

- 备份、导出、导入、恢复、回滚、清理、失败都会记录在本机。
- 按「天 + 操作类型」分组，默认折叠成一张卡，展开后显示每条明细。

### 界面

- 简体中文 / English，可在设置中切换，默认简体中文。
- 高对比度、支持动态字体（Dynamic Type）与辅助功能大字号。
- 内置法律确认页、安全说明与第三方致谢页。

## 0.7.1 新增内容

更快！更安全！更丝滑！

0.7.1 加入备份加密，扫描大幅提速，设置页重新分组。

**备份加密**

- 备份默认加密，只有这台手机能打开；选择不加密需要多确认几步。
- 多一道保护：可开启「打开加密备份前验证」：面容 ID、触控 ID 或锁屏密码。
- 加密备份支持浏览、预览、找回单个文件、对比和校验。
- 未加密的旧备份可以改为加密。
- 批量备份开始前选择一次是否加密。

**恢复密码**

- 密钥丢失后（换签名重装、钥匙串被清空、换手机），用恢复密码找回加密备份。
- 第一份加密备份完成后提示设置，可在设置 › 备份加密里修改或移除。

**导出与 Wi‑Fi 迁移**

- 导出时可设密码，导入时输入；密码错误不会导入任何内容。
- Wi‑Fi 迁移全程加密，密钥在二维码里，只有扫码的手机能解开。
- 录屏、投屏时隐藏二维码，截屏后提醒不要外传。

**备份存储**

- 备份移到 App 自己的文件夹，默认不在「文件」App 里显示，也不进 iCloud 和电脑备份；可在设置 › 备份存储里打开。
- 从 0.7.0 升级时自动迁移原有的备份、回收站和记录。

**备份与恢复**

- 备份和恢复各改为一张流程面板，分步显示进度。
- 每个 App 的备份按时间线排列，新增备份详情页。
- 恢复前完整核对备份，失败时可退回恢复前的数据。
- 批量备份的进度与结果页改版。
- 备份时数据持续变化，会提示检查 App 是否仍在运行。

**性能**

- 首页扫描：大幅提升。
- 大文件首次打开：大幅提升；
- 再次打开和搜文件：大幅提升。

**设置**

- 设置分为备份、安全、应用、存储与清理、关于五组。
- 新增「备份加密」页：密钥状态、打开前验证、恢复密码、重置密钥。
- 「App 索引」与清除合并为一行；「检测更新」改为版本号旁的按钮。

**其他**

- 清理页的「全选」与「清空选择」合并为一个开关。
- 应用图标在各页面显示一致。

**修复**

- 修复了删除备份被打断时留下半截备份的问题。
- 修复了选 App 时滑动卡顿的问题。
- 修复了个别特殊文件导致整份备份失败的问题。
- 修复了文件名含韩文、日文或带重音字母时备份少文件、恢复被拒的问题。
- 修复了恢复快速备份时误报「目标 Library 在安全备份后发生变化」的问题。
- 修复了误报「1 个受限」的问题。
- 修复了首页工具按钮红点点开后不消失的问题。
- 修复了打开 App 时误弹「有操作正在进行」的问题。

**升级须知**

- Wi‑Fi 迁移要求两台手机都是 0.7.1 或更高版本。
- 升级后不要装回 0.7.0：旧版打不开加密备份，也找不到新的备份位置。
- 删除 WQManager 会同时删除备份；换手机请用 Wi‑Fi 迁移或带密码导出。
- 恢复密码和导出密码无法找回。
## 0.7.0 新增内容

0.7.0 全面重做了界面，接通了备份与记录的流程，并让恢复、回收站和备份更安全、更可靠。

**首页**

- 顶部总览卡显示所有 App 的数据占用和 iPhone 已用空间，下方是「空间变化」「备份」两张小卡和工具入口。
- 轻点某个 App，操作面板会从底部弹出；面板上的「当前情况」显示 7 天变化、备份、缓存和回收站，轻点任一格即可跳到对应页面。
- 列表新增多种排序方式；搜索时顶部卡片会自动收起，结果不再被键盘挡住。
- 名称较短的 App 显示真实名称，不再只显示 Bundle ID。
- iOS 26 上 Apple 自带 App 的图标改用系统渲染好的版本，不再缺少图案；图标加载时显示占位闪光。

**工具**

- 新增工具页，空间变化、大文件、搜文件、批量备份和共享数据都集中在这里。
- 搜文件的匹配和排序改在后台进行，扫描时输入也不再卡顿。

**备份**

- 备份总览可按 App 或按时间查看，每个 App 都有自己的备份列表。
- 新增「新建备份」和「备份当前数据」，不必再先回首页找 App。
- 选择「校验备份内容」即可核对备份是否完好，每个版本都会显示最近一次校验的时间。
- 无法读取的备份会集中显示在「异常备份」里，并说明原因。
- 现在可以直接从备份页恢复：会先按 Bundle ID 找到设备上的 App，再进入恢复工作台。
- 快速备份不再包含 `Library/Caches`，与 Apple 自己的备份一致。
- 备份期间有文件发生变化时，会重新读取这些文件，不再导致整次备份失败。
- 批量备份改为排队依次进行；备份或导入完成后，会提示接下来可以做什么。

**清理**

- 已选的空间会在圆环和底栏中实时显示。
- 确认清理改为长按，避免误触；清理时按 App 逐个显示进度。
- 清理完成后，可直接查看操作记录。
- 切到其他标签页时，清理和扫描会在后台继续。

**记录与设置**

- 轻点一条记录即可查看操作详情；向左轻扫可删除记录，或复制路径和错误信息。
- 记录页、设置页和同意页换上了新样式；同意页按条目分段，并可打开完整文档。

**安全**

- 恢复、修复中断的恢复、移入或移出回收站时，如果目标 App 正在运行，操作会被拒绝。
- 系统无法判断 App 是否在运行时，会先请你确认已关闭，确认后才继续。
- 从不确定由哪些 App 使用的共享容器中移出项目，也需要先确认。
- 回收站在删除前会校验项目，删除失败时会给出提示。

**其他优化**

- 标签栏会随滚动缩小，再次轻点当前标签即可回到顶部。
- 修复了 iOS 26.5 上无法列出 App、名称显示乱码的问题。
- 修复了 iOS 26 上应用页和备份页放置搜索按钮时崩溃的问题。
- 分享收件箱和回收站现在使用签名中实际的 App Group。
- 日期和大小统一跟随 App 内选择的语言；切换深浅色后，边框颜色也会随之更新。

## 0.6.2 新增内容

- 恢复工作台：从「应用」里某个 App 打开，按时间倒序列出它的备份，先校验备份内容，
  再列出恢复时会新增、替换或清空的目录。备份页也能进入，但没有目标 App 时看不到与
  当前数据的差异。
- Wi‑Fi 分享：「找回文件」里选中某个文件版本后生成二维码或链接，同一网络下的设备可
  直接下载；15 分钟失效，离开页面或切到后台立即停止。
- Wi‑Fi 迁移：备份操作菜单把整份备份打包成迁移包，新机扫码、从照片识别或粘贴
  迁移码接收，先核对 SHA-256，再校验清单与内容，最后进入恢复预检。
- 外部迁移码链接：系统相机扫到的 `wqmanager://receive` 链接会直接进入接收流程，只有
  通过 `WQMMigrationCode` 校验的链接才会被接受。
- 从照片识别迁移码：接收页可以从相册选截图或照片，自动找出其中的迁移码；只认二维码，
  超过 40 MB 的照片会被拒绝。

## 0.6.1 新增内容

- 「应用 → 应用工具 → 共享容器」列出发现的 App Group，并显示标识符、已测得的大小与归属依据。
- 可读 App Group 中选中的项目可移到回收站，确认时会说明对共用该容器的 App 的影响。
  可读的扩展容器支持浏览和导出。

## 0.5.1 新增内容

- 共享容器：App Group 与扩展容器只读总览，按证据分段，每行标注归属来源，读不到的进「归属未知」。
- 目录快照：目录页先显示当前各文件夹占用；记录两次元数据快照后可对比定位目录增长。
- 首页索引扫描切页后继续，进度胶囊不再跟到其他页面，也不挡那边的操作。

## 0.5.0 新增内容

- 跨 App 全局文件搜索：结果边扫边出，支持类型/大小筛选、三种排序、原地预览与打开所在目录。
- 空间变化支持「较上次 / 近 7 天 / 近 30 天」、合计趋势图与合计变化摘要。
- 文件审计与导出中心：大文件/重复文件、按 App 的 SHA-256 重复确认、每个 App 至少保留一份、
  分享或存储到「文件」，完成目标写入后才记为成功。
- 安全与一致性修复：跨 App 的重复分组不再暗示可以互相替代；重复清理不能选中 App 的最后一份；
  导出取消/失败会清理临时目录；上次中断的操作在下次启动时标记为已中断。

## 0.4.0 新增工作流

- 应用页左上角「应用工具」：空间变化与批量备份。历史保留最近 60 次扫描，
  容器更换或缺少有效测量后重新累计；变化值不是可清理空间。
- App 操作面板 →「文件查找」：大文件排序、名称/路径搜索、扩展名与最小大小筛选，
  可预览或打开所在目录。索引上限为 50,000 个文件/100,000 个条目，最多显示 1,000 项；
  读取不全会标记部分结果。
- App 操作面板 →「自定义备份」：点击目录下钻，点击圆圈选择，最多 128 个目录。
  恢复只替换选中的目录，其他目录保留；只选 Documents 的精简备份可能不包含设置或登录状态。
- 备份菜单：备注、重要备份保护、内容浏览与对比。保护的备份不计入普通保留数量，
  删除前需先解除保护；备注与保护随导出/导入保留。保护标记由 0.4.0 及以上版本执行。
- 对比仅限同一 App、相同目录范围。默认比较路径、大小和时间，按需启动完整内容校验；
  只比较普通文件，不比较空目录、链接和特殊文件。
- 快速/完整备份继续使用格式 2，自定义备份使用格式 3，旧版应升级到 0.4.0 再导入格式 3。
- 批量任务串行执行，停止时先完成当前任务；保持 App 在前台，进入后台后暂停后续任务。
  队列会保存，重开后可明确选择继续未完成项；中断的 App 会重新备份，并重新校验容器身份。

### 记录页徽标与空态（0.4，构建 16）

- 记录页状态徽标保留完整宽度，空间不足时改为压缩副标题，成功/已回滚 不会再被裁成一个字；
  副标题最多两行。
- App 索引过期时使用警示色并追加「· 下拉可重试」，失败的刷新不再和普通说明同色。
- 清理页没有可清理对象时收起选择计数与快捷筛选，点按空卡片即可重新扫描。
- 备份行时间改为今天/昨天/日期 + 时间，同一 App 的多份备份更容易区分。

### 性能与结构化文件（0.4，构建 15）

- 扫描时逐步显示 App，操作面板新增「刷新这个 App」，单独校验身份并统计大小，
  不会生成一次整表空间历史。
- 文件搜索增加 180 毫秒防抖，在后台筛选一次排序的索引。
  文本/JSON 读取和图片解码移到后台；文本最多显示 64 KiB，图片缩略图最长边最多 4096 像素。
  完整源文件仍可分享，截断提示与文本布局不再重叠。
- 文件预览可打开 plist 与 SQLite 数据库：格式按文件头判断，`.plist`、`.db`、
  `.sqlite`、`.sqlite3`、`.sqlitedb` 以及没有扩展名的数据库（例如 `Envelope Index`）
  都能进入检查台。先关闭来源 App，复制期间保持页面打开：横幅可随时取消，
  取消后不会留下半份工作副本。二进制/XML plist 按树展开，每页 200 项；
  SQLite 显示普通表、结构和每页 100 行的数据，翻过末页时提示「已经是最后一页」。
- plist 上限 8 MiB，数据库与 WAL 合计上限 512 MiB；每个值最多 4 KiB，BLOB 显示大小。
  可导出用户选中的一张表，CSV 上限 10000 行/16 MiB，沿用值显示上限，超限移除未完成文件。
  文件变化或存在活动恢复日志时停止读取，SQLite 只打开工作副本。
- App 操作面板、备份/恢复失败提示均可直接进入访问能力诊断。
- 新增 GitHub Actions 配置检查、本地回归测试与模拟器 UI 流程。

后续拓展计划见 [围绕 WQ 的下一步](docs/NEXT_STEPS_WQ.md)。

### 访问能力诊断（0.4，构建 14）

设置 →「访问能力」显示实际签名的 App Group 状态、设备与系统 build，
可从已有索引中选择一个 App，检查 token、容器身份、目录打开与读取。
失败结果给出刷新索引、重新签名或导出报告等对应建议。

每个目录最多抽样 64 个直接条目；Documents、Library、tmp 各尝试读取
一个普通文件的最多 1 字节。空目录不算文件读取成功，抽样通过也不代表
整个容器可读。共享 App Groups、扩展、系统容器和写入能力标记为未验证。
诊断沿用 WQ 获取访问的流程，只临时使用工具自己的 App Group 缓存，
不写入目标 App，也不启动全盘扫描。

右上角可主动导出 JSON 报告，包含环境、失败阶段和错误码，去除 App 名、
Bundle ID、完整路径、token、原始日志和文件内容。报告只在本机生成，
由用户选择分享。模拟器和合成样本会明确标记，不能作为真机兼容性证据。
当前界面版本为 0.7.1（构建 10），检查更新使用发布修订号比对 GitHub 标签。

## 关于图标（未越狱真机）

iOS 不允许没有对应 entitlement 的第三方 App 向 IconServices 请求别的 App 的
图标。在未越狱设备上，系统会直接拒绝：

- `LaunchServices`：`-54 "process may not map database"`，图标查询只会返回
  通用占位记录；
- `iconservicesagent`：`-609 "Client is disallowed from making such an icon
  request"`。

系统只允许「自己的图标 / 第一方图标 / CoreType 图标」。因此 WQManager：

1. 先尝试系统允许的本地来源；
2. 对返回的图片做指纹识别，丢弃所有 App 都一样的灰色占位图；
3. App Store 应用通过 Apple 公开的 iTunes Lookup 按 Bundle ID 取官方图标；
4. 其余情况显示首字母占位块。

所以，通过第三方签名工具安装、没有 App Store ID 的 App 仍可能只显示字母块：
既没有我们能读取的本地图标，也没有可查询的公开图标。

## 环境要求

- 文档使用 Xcode 27.2 和 iOS 27.2 SDK 构建。
- 部署目标 iOS 26.0+。
- 真机构建需要签名身份，App 与分享扩展都需要 App Group
  `group.mumu.wqmanager`。
- 通过 Xcode 构建真机版本时，启用 App Group 需要付费 Apple Developer 账号。
  真机构建及发布包见[构建说明](docs/BUILDING.md)。

## 构建

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild \
  -project WQManager/WQManager.xcodeproj \
  -scheme WQManager \
  -configuration Debug \
  -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath /tmp/WQManager-DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  build
```

安装到已启动的模拟器：

```sh
xcrun simctl install booted \
  /tmp/WQManager-DerivedData/Build/Products/Debug-iphonesimulator/WQManager.app
xcrun simctl launch booted mumu.pduola.WQManager
```

真机签名、App Group、分享扩展与常见构建问题见
[docs/BUILDING.md](docs/BUILDING.md)。

## 目录结构

```
WQManager/
  WQManager.xcodeproj/           JSON 格式 Xcode 工程
  WQManager/                     主 App 源码
    WQAccess.m                   App Group 容器查询 + 沙盒 token
    WQLaunchServices.m           Launch Services 显示名查询
    WQMAppScanner.m              App 枚举与大小统计
    WQMAppIconService.m          图标解析、占位图识别、联网回退
    WQMBackupService.m           快速/完整备份编排
    WQMBackupStore.m             备份仓库与 manifest 校验
    WQMRestoreService.m          恢复、安全备份、回滚、恢复日志
    WQMBackupArchiveService.m    .wqbackup 导入/导出
    WQMCacheService.m            清理扫描与按目录选择模型
    WQMCleanerViewController.m   清理界面与确认流程
    WQMHistoryViewController.m   分组操作记录
    WQMSettingsViewController.m  设置、许可、致谢
    WQMCreditsViewController.m   第三方致谢（含头像）
    Base.lproj/, zh-Hans.lproj/, en.lproj/   界面与文案
  WQManagerShare/                分享扩展（.wqbackup 收件箱）
scripts/prepare_ci_project.rb    托管构建机用的 CI 工程生成脚本
docs/                            架构、构建、FAQ、截图
```

## 工作原理

简述：App 数据容器位于
`/private/var/mobile/Containers/Data/Application/<UUID>`，普通第三方进程无法
打开。WQManager 通过 App Group 容器查询 API 与 `worse_query` 的
`Library/Caches` 路径技巧，取得该容器的 sandbox extension token，消费 token
后即可进行普通 POSIX 读写。「清理」页在删除缓存或临时文件前会重新核对容器的
device/inode、规范路径和符号链接祖先链。

完整设计、备份包格式、恢复状态机与威胁模型见
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)。

## 隐私

- 没有统计、没有账号、没有本项目运营的服务器。
- 备份、选中的文件和报告均在本机处理，由用户主动导出或分享。
- 查询公开 App Store 图标时会向 Apple 的 iTunes Lookup 发送 Bundle ID，手动检查更新时
  会访问 GitHub。详见 [FAQ](docs/FAQ.md)。
- 操作记录与诊断日志都保存在 App 容器内。

## 已知限制

- 只支持 iOS 26 及以上。
- 能否访问 App 数据、App Group 和扩展容器取决于系统、签名与容器的访问权限。
  系统目录、其他 App 的包体和 SpringBoard 缓存不在处理范围内。
- 恢复只写回同一个 App（同 Bundle ID），不支持把 A 的数据放进 B。
- 备份是明文目录，拿到文件就能读。
- 旧格式的加密备份已无法打开，只会列出供删除。删除 WQManager 会删除它的备份。
- 不要降级到 0.7.0：它找不到新的存储位置。
- 第三方 App 图标受系统限制，详见[关于图标](#关于图标未越狱真机)。
- 界面按 iOS 26 设计，后续系统版本上可能出现差异。

## 致谢

没有这些项目和人，就没有 WQManager。

| | 作者 | 项目 | 贡献 |
|---|---|---|---|
| <img src="docs/images/avatars/kolbicz.png" width="44"> | [kolbicz](https://github.com/kolbicz) | [WQFiles](https://github.com/kolbicz/WQFiles) | 容器访问、容器枚举、Launch Services 显示名查询与文件系统安全辅助（GPL-3.0-or-later）。 |
| <img src="docs/images/avatars/forcequitos.png" width="44"> | [Taj C (forcequitOS)](https://github.com/forcequitOS) | [worse_query](https://github.com/forcequitOS/worse_query) | 让容器访问成为可能的沙盒扩展技术（GPL-3.0-or-later）。 |
| <img src="docs/images/avatars/murk-sus.png" width="44"> | [murk-sus](https://github.com/murk-sus) | [KAMUI](https://github.com/murk-sus/kamui-escape) | 使用 `fsgetpath` 枚举容器的实现参考。 |
| <img src="docs/images/avatars/huamidev.png" width="44"> | [huamidev](https://github.com/huamidev) | [GestaltX](https://github.com/huamidev) | 关于页、许可展示与双语文档的参考。 |
| <img src="docs/images/avatars/joihouse.png" width="44"> | [JoiHouse](https://github.com/JoiHouse) | [WQManager](https://github.com/hseons/WQManager) | 界面重做与日常维护。 |

使用的 Apple 框架：UIKit、Foundation、LaunchServices（公开 API）、
CoreUI/IconServices（私有，经 `dlopen` 保护后运行时查找）、
UniformTypeIdentifiers、Security、System。

完整第三方许可文本：[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

## 参与贡献

欢迎提 Issue 与 Pull Request。请先阅读 [CONTRIBUTING.md](CONTRIBUTING.md) 与
[SECURITY.md](SECURITY.md)。

## 许可证

WQManager 是自由软件，按 **GNU General Public License v3.0 or later** 发布。
见 [LICENSE](LICENSE)。

由于本项目包含 GPL-3.0-or-later 的衍生代码，任何分发版本都必须继续使用
GPL-3.0-or-later 并保留上游声明。

## 免责声明

请自行承担使用风险。本软件按设计会删除和覆盖 App 数据。使用前请阅读
[DISCLAIMER.md](DISCLAIMER.md) 与 [SAFETY.md](SAFETY.md)。
