# 0.7.0（构建 9）界面重做、备份与记录流程发布验证

日期：2026-12-08（Asia/Shanghai）。主 App 与分享扩展显示版本 0.7.0，构建号 9；
`WQMReleaseVersion` 跟随 `MARKETING_VERSION`，同为 0.7.0。Git 标签应为 v0.7.0。

构建号必须高于 GitHub 上发布的 0.6.2（build 8）：`CFBundleVersion` 必须单调递增，
设备才会把新包识别为升级。开发期间的测试包一直沿用 build 8，发布前改为 9。中间的
构建全是本地测试包，不进发布线。文件名只带版本：`WQManager-<marketing>.ipa`、
`WQManager-<marketing>-dSYM.zip`，不写构建号、签名方式或 bundle id。

## 本次完成

完整的用户可见改动见 `CHANGELOG.md` 的 0.7.0 段，这里只列重点。

1. **界面重做**：首页总览卡与「空间变化」「备份」小卡、从底部弹出的操作面板、
   工具页，以及重做的备份、清理、记录、设置和同意页。标签栏随滚动缩小，再次轻点
   当前标签回到顶部。
2. **备份与记录流程**
   - 备份总览可按 App 或按时间查看；新增「新建备份」「备份当前数据」；可直接从
     备份页进入恢复工作台。
   - 「校验备份内容」、异常备份集中显示；批量备份排队依次进行。
   - 记录可查看详情、左滑删除或复制路径和错误信息。
3. **备份可靠性**
   - 快速备份不再包含 `Library/Caches`。
   - 备份期间变化的文件会逐项核对并重新读取（最多 3 轮），不再导致整次备份失败；
     仍在变化的文件写进备份清单（`ChangedDuringBackup` / `ChangedDuringBackupCount`，
     快速备份排除的目录写进 `ExcludedPaths`）。
4. **安全**
   - 判断 App 是否在运行分为三种结果：在运行就拒绝；无法判断时先请用户确认已关闭；
     恢复、修复中断的恢复、移入或移出回收站都遵守同一规则。
   - 六处破坏性操作共用 `WQMTwoStepConfirmation`，两步按顺序通过才执行。
   - 回收站删除前校验项目；每次移入前重新核对容器身份、路径和文件本身。
5. **名称与图标**
   - iOS 26.5 上 LaunchServices 数据库的新布局；名称较短的 App 显示真实名称
     （`WQLSInlineString`）。
   - iOS 26 上 Apple 自带 App 使用系统已渲染的图标（`WQMRenderedIconData`），图标
     缓存升级到 `AppIcons-v7`；应用列表和批量备份页加载图标时显示骨架闪光。
6. **其他修复**
   - 清理页切换标签不再中断清理和扫描。
   - 日期和大小跟随 App 内语言；边框颜色随深浅色更新；「访问能力」先切回发起操作
     的标签页；空间透镜返回时停止测量。
   - iOS 26 上放置搜索按钮的崩溃；操作记录、图标服务的多线程崩溃。
7. **开发相关**
   - 扫描计时 `WQMPerf`，只在 Debug 或以 `WQM_PERF=1` 编译时生效。
   - 删除约 1100 行没有调用方的代码、56 条无用文案；重复的样式实现合并到
     `WQMTheme`。

## 文档同步

- `CHANGELOG.md` 补 0.7.0 段。
- 两份 README 新增「0.7.0 新增内容」，截图换成 0.7.0 的九个页面，版本改为 0.7.0
  （构建 9）。
- `SAFETY.md` 写明正在运行的 App 如何处理。
- `docs/FAQ.md`、`docs/ARCHITECTURE.md`、`docs/BUILDING.md` 更新到 0.7.0；
  BUILDING 新增「Scan timing」。

## 已执行验证

- `python3 tests/check_project.py`：通过。
- `bash tests/run_tests.sh`：34 个测试程序全部通过（新增内嵌短名称、系统图标数据
  两组）。
- Debug / iOS Simulator 构建：成功，0 警告。
- Release / iphoneos 构建：成功，0 警告；不带 `WQM_PERF=1` 的发布二进制不含计时
  代码。
- iPhone 17 Pro / iOS 26.5 模拟器 XCUITest：51 个用例全部通过。
- 改动前后 5 个页面的中英文截图逐像素比对：合并样式实现后外观没有变化。
- iOS 26.5.2 真机：
  - 此前在真机上一直备份失败的 App，现在备份成功。
  - 名称较短的 App 显示真实名称；Apple 自带 App 的图标完整；应用列表与批量备份页
    的图标加载效果正常。
  - 扫描计时（281 个 App）：首页扫描 5.4 秒、清理扫描 1.37 秒、大文件 26.5 秒，
    其余在毫秒级。

## 边界与后续验收

- **GitHub CI**：合并到 pre-release 时 CI 仍在排队，以合并到 main 的 PR 上的 CI 结果
  为准。
- **大文件、搜文件较慢**：两个页面各自遍历全部容器，实测 26.5 秒，离开页面即丢弃。
  下一版做共享文件索引与建清单提速（见扫描优化方案）。
- **未加密**：Wi‑Fi 分享与迁移仍是明文 HTTP，同网段的被动监听能读到内容；已写进界面、
  FAQ 与 SECURITY.md，加密留待后续版本。
- 快速备份不含 `Library/Caches`；恢复一份快速备份后，App 的缓存为空，由 App 重新
  生成。

## 反馈

遇到问题或有建议，欢迎到 [GitHub Issues](https://github.com/hseons/WQManager/issues)
提出。请附系统版本、App 名称、操作步骤和截图；崩溃日志在
「设置 → 隐私与安全性 → 分析与改进 → 分析数据」。

## 分发产物

发布包生成后补上：`WQManager-0.7.0.ipa` 的签名方式、架构、版本与构建号、App Group、
SHA-256，以及 `WQManager-0.7.0-dSYM.zip` 中主二进制与扩展的 UUID。
