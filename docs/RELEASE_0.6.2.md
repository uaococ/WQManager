# 0.6.2（构建 8）恢复工作台与 Wi‑Fi 迁移发布验证

日期：2026-12-01（Asia/Shanghai）。主 App 与分享扩展显示版本 0.6.2，构建号 8；
`WQMReleaseVersion` 跟随 `MARKETING_VERSION`，同为 0.6.2。Git 标签应为 v0.6.2。

构建号只要高于 GitHub 上发布的 0.6.1（build 7）即可：`CFBundleVersion` 必须单调
递增，设备才会把新包识别为升级。中间的构建全是本地测试包，不进发布线。文件名只
带版本：`WQManager-<marketing>.ipa`、`WQManager-<marketing>-dSYM.zip`，不写
构建号、签名方式或 bundle id。

## 本次完成

1. **恢复工作台**：`WQMRestoreWorkbenchViewController`
   - 入口两处：「应用 → 某个 App → 恢复工作台」按时间倒序列出该 App 的备份；
     「备份 → 某份备份 → 恢复工作台」只看这一份，没有目标 App 时提示从「应用」
     打开才能看到与当前数据的差异。
   - 先跑 `WQMRestoreVerifyBackup`，再逐目录算影响：新增 / 内容一致 / 用备份替换
     / 清空（备份里没有这个目录）/ 当前也是空 / 无法完整比较。
   - 继续按钮要求校验通过、每个请求的目录都算出了影响、且没有「未知」，否则置灰。
   - 工作台只收窄用户同意的范围，原有的输入 App 名称确认、自动安全备份、恢复
     journal 与回滚一条都没省。
2. **Wi‑Fi 分享**（`WQMWiFiShareSession` / `WQMWiFiShareViewController`）
   - 「找回文件」里选一个文件版本 → Wi‑Fi 分享，显示二维码与链接；同一网络下的
     设备用浏览器即可下载该文件。
   - 监听只绑 Wi‑Fi 接口，路径是每次会话随机的小写 UUID，只应答 `GET`/`HEAD`，
     其余一律 404 并断开；最多 3 个连接，每个连接 20 秒空闲超时，会话 15 分钟到期。
   - 离开页面、切后台、Wi‑Fi 断开或超时都会结束会话并删除暂存副本。
   - 传输未加密，界面与文档都写明要在可信网络下使用。
3. **Wi‑Fi 迁移**（`WQMMigrationTransfer` / `WQMMigrationArchive` / 接收页）
   - 备份操作菜单里的「Wi‑Fi 迁移」把整份备份打包为 AppleArchive 包，给出迁移码
     `wqmanager://receive?url=…&sha256=…`；新机扫码或粘贴后下载。
   - 迁移码解析严格：长度、scheme/host、恰好两个 query 项、64 位小写 hex、
     只允许 http（不接受 https）、端口 1024–65535、路径必须是 37 字符的 UUID、
     主机必须落在私有网段（10/8、172.16/12、192.168/16、169.254/16、fc00::/7）。
   - 接收端用 ephemeral 会话，禁蜂窝、禁跳转、无缓存无 Cookie，25 秒请求超时、
     15 分钟资源超时，接受上限是剩余空间的一半；响应必须 200 且字节数与
     `Content-Length` 相等。
   - 解包前先比对整包 SHA‑256；解包只接受 `REG`/`DIR`，拒绝链接、ACL、xattr，
     路径分量不许为空、不许 `.`/`..`、不许反斜杠与控制字符，父目录必须先出现，
     文件用 `O_CREAT|O_EXCL|O_NOFOLLOW` 创建，失败删掉半成品目录。
   - 导入后二次读回备份记录再发布，然后在恢复预检里等用户选目标 App 并确认。
4. **外部迁移码链接**：`SceneDelegate` 现在识别 `wqmanager://receive`，经
   `WQMMainTabBarController openMigrationCode:` 进入接收页并预填。只有
   `WQMMigrationCode parse:` 通过的字符串才会被接受，其余静默丢弃；
   `wqmanager://import` 与 `.wqbackup` 文件路径行为不变。
5. **修复**：`WQMReleaseVersion` 改回跟随 `MARKETING_VERSION`。build 7 的包里它
   还是 `0.5.0`，会让 0.6.1 被判成有更新可用。

## 文档同步

- `CHANGELOG.md` 补 0.6.2 段。
- 两份 README 补 0.6.2 段，截图与诊断说明里的版本改为 0.6.2（构建 8）。
- `docs/ARCHITECTURE.md` 新增「Restore Center」与「Wi‑Fi sharing and migration」
  两节，补 Security and privacy 与 Known sharp edges 的对应条目。
- `docs/FAQ.md` 补 Wi‑Fi 迁移、私有网段限制、恢复工作台、单文件分享四条问答，
  并在隐私问答里说明两个网络功能都不出局域网。
- `SECURITY.md` 的 in‑scope 覆盖共享容器写入/移到回收站、局域网监听与迁移接收，
  并写明「同一 Wi‑Fi 上的被动窃听」是已记录的属性而非漏洞。
- `docs/BUILDING.md` 补 `scripts/sign_ldid.sh` 的用法（0.6.1 的文档改写把它删掉了）、
  Release 构建命令、`WQM_UI_WIFI_LOOPBACK` 开关与 UI 测试里的两个环境变量。

## 已执行验证

- `python3 tests/check_project.py`：通过（语法、plist/entitlements、本地化键一致性、
  占位符、`git diff --check`）。
- `bash tests/run_tests.sh`：28 个测试程序全部通过（新增
  `WQMBackupFileRecoveryTests`、`WQMWiFiShareTests`、`WQMMigrationCardReaderTests`）。
- `tests/WQMBackupRestoreTests.m` 新增 4 条迁移码 deep link 断言：正常码可往返解析、
  `receive` 换成 `import` 被拒、多一个 query 项被拒、公网地址被拒。
- Debug / iOS Simulator 构建：成功。
- Release / iphoneos 构建：成功；主 App 与分享扩展均为 0.6.2 / 8，
  `WQMReleaseVersion` = 0.6.2。
- iPhone 17 / iOS 26 模拟器 XCUITest：31 个用例全部通过（含接收页三条入口、
  从照片识别迁移码的入口断言）。
- 发布二进制 `strings | grep -c WQM_UI_WIFI_LOOPBACK` = 0，确认 Debug 后门未进包。

## 边界与后续验收

- **真机未验**：本轮产物是 ldid 伪签名，未在真机安装。装机后需要确认
  ① 设置里的 App Group 状态是 `group.mumu.wqmanager`；② `http://192.168.x.x`
  的明文下载在实际 ATS 策略下是否放行（现有 UI 测试只跑 127.0.0.1）；
  ③ 两台真机之间的迁移包下载、校验与恢复预检是否走通。
- **IPv6-only 网络**：迁移码只接受 `fc00::/7`。运营商或路由器只下发全局单播 IPv6
  时，会提示「此网络地址不适合迁移」，此时改走导出 `.wqbackup` 再导入。
- **未加密**：两个网络功能都是明文 HTTP，同网段的被动监听能读到内容，这是设计选择，
  已写进界面、FAQ 与 SECURITY.md。
- 共享容器清理仍只对可读容器开放写入；第三方容器的写入未评估，卸载 App 会一起
  删掉回收站。

## 反馈

遇到问题或有建议，欢迎到 [GitHub Issues](https://github.com/hseons/WQManager/issues)
提出。请附系统版本、App 名称、操作步骤和截图；崩溃日志在
「设置 → 隐私与安全性 → 分析与改进 → 分析数据」。

## 分发产物

- `WQManager-0.6.2.ipa`，ldid 签名，主 App 与分享扩展均为 arm64、0.6.2 / 8。
- 携带 App Group `group.mumu.wqmanager`（App 与扩展都写入），bundle id 保持
  `mumu.pduola.WQManager`。
- SHA-256：`170a804d86cb8d79328a4c8bc131f4e70725365b60ad3adef27bafff328bf5c6`，
  同时写在 `WQManager-0.6.2.ipa.sha256`。
- 调试符号：`WQManager-0.6.2-dSYM.zip`，主二进制 UUID
  `7345808F-B70B-310B-9AC3-6891EFBC979D`，扩展
  `ED2ACD42-CE73-37B4-A1AE-805094902D74`。
- 安装说明与真机验证点见 `dist/README-0.6.2.txt`。
