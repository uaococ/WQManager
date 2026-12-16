# 0.6.0（构建 6）共享容器清理发布验证

日期：2026-11-28（Asia/Shanghai）。主 App 与分享扩展显示版本 0.6.0，构建号 6；
Git 标签应为 v0.6.0。

构建号沿用这条线（5 → 6），不重置为 1：`CFBundleVersion` 必须单调递增，设备才会
把新包识别为升级。文件名沿用 `WQManager-<marketing>-build<build>-unsigned.ipa`。

## 本次完成

1. **共享容器清理**（issue #4 的第二半，浏览已在 0.5.1）：
   - 「共享容器」里，仅本构建拥有 entitlement 的 App Group 标「可清理」，
     打开后选择模式下多出「移到回收站」；其余容器保持只读。
   - 确认分两级：先说明「这个容器可能被其他 App 共用，移走后它们读同一目录也会
     看不到」，单文件点一次继续即可；多选或含文件夹要再输入「移动」。
   - 不直接 unlink：项目移入 WQManager 自己 App Group 里的 `SpaceLensTrash`，
     清单记录来源目录，设置 → 回收站可还原；每次移动写一条删除记录，
     记录页能看到是哪个容器、多少字节。
   - 权限判定只认 entitlement：怀疑归属的 Group 不给清理按钮，避免拆掉别的 App。
2. **空间变化折线**：
   - 每段按方向着色（涨红、跌绿、持平灰），右上标出最新增量，左上标出最新大小。
   - y 轴留 14% 呼吸空间与底部基线，长历史按 72 点抽稀，始终保留最新点；
     时间轴上给最小间距，避免点挤在一起。
   - 抽稀后仍逐点检查「可比较」标记，容器变化处才断开，不会把两段连成一条。
3. **共享容器「0 个」的解释**：无 App Group 授权的构建会写明原因与重签要求，
   不再把签名限制显示成「设备上没有共享容器」。
4. **修复**：扫描历史里一条日期越界（无符号乘法回绕）会让整份历史读不出来，
   现在记录时拒绝越界日期、加载时跳过坏行。

## 已执行验证

- `python3 tests/check_project.py`：通过（语法、plist/entitlements、本地化键一致性、
  占位符、diff 空白）。
- `bash tests/run_tests.sh`：26 个测试程序全部通过。
- Debug / iOS Simulator 构建：成功。
- iPhone 17 / iOS 26 模拟器 XCUITest：20 个用例全部通过，新增
  `testContainersCleanupMovesFileToTrash`（可清理标记 → 选择 → 销毁按钮 → 确认 →
  文件离开容器 → 空态），并保留 19 个既有用例（共享容器总览/浏览/英文界面/
  真实采集空态、扫描跨 tab、空间变化、备份与导出等）。
- Release / iphoneos 构建：成功；主 App 与分享扩展均为 0.6.0 / 6。
- `git diff --check`：干净。

## 边界与后续验收

- **本轮产物未签名**，未在真机安装。真机需确认：重签保留 App Group 后，
  自有 Group 的「移到回收站」是否成功、回收站还原是否回到原目录、
  其他 App 读取共享目录时的即时反应。
- 只对 entitlement 内的 Group 开放清理；第三方 Group 的写入仍未评估。
- 回收站放在 WQManager 的 App Group 里，卸载 App 会一起删除。
- 目录快照仍只记录元数据；扫描在后台继续时与备份/导出并行读取容器的
  极端重试情况未变。

## 反馈

遇到问题或有建议，欢迎到 [GitHub Issues](https://github.com/hseons/WQManager/issues)
提出。请附系统版本、App 名称、操作步骤和截图；崩溃日志在
「设置 → 隐私与安全性 → 分析与改进 → 分析数据」。

## 分发产物

- `WQManager-0.6.0-build6-unsigned.ipa`，1,022,757 字节；主 App 与分享扩展均为 arm64。
- 版本 0.6.0 / 构建 6 已验证（`Info.plist` 与扩展 plist 一致）；
  不含描述文件和代码签名，需要用自己的方式重签后安装。
- 重签必须保留 App Group `group.mumu.wqmanager`。
- SHA-256：`d0ca137fd75572c5d1a97df1669b0d803e5ee3569a7aaa01878f5cba09e90093`
  （同时写在 `WQManager-0.6.0-build6-unsigned.ipa.sha256`）。
- 调试符号：`WQManager-0.6.0-build6-dSYM.zip`（1,760,897 字节），
  主二进制 UUID `2CA900C6-CC46-36B6-BC0F-F2AECD19E31F`。
- 安装说明与真机验证点见 `dist/README-0.6.0-build6.txt`。
