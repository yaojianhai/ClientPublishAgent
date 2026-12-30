macOS 正式分发
==============

制作升级包时，请先在手工打包页选择升级类型并填写升级简介。
直接运行升级脚本时，将环境变量 CLIENT_PUBLISH_UPGRADE_TYPE 设为 mandatory（强制升级）
或 optional（可选升级），将 CLIENT_PUBLISH_UPGRADE_DESCRIPTION 设为本次升级的非空简介。
仅生成安装包或补传已有升级包时无须填写。

安装包和升级包均须配置 Developer ID Application 证书和 notarytool 钥匙串配置。
应用与 DMG 均需签名、公证、装订并验证票据。公证中断时可按下方说明恢复。
输出目录 OutputPatchPackage 包含完整应用映像 app_v旧版本_to_v新版本.dmg、
mac_app_update.json 及可用的差分映像。发布流程将清单和本次更新文件归档成
osx-架构-目标版本.zip，按渠道上传到对应平台和构建编号的目录。
正式版 https://repo.gildata.com:443/artifactory/Release_local/WarrenqF1/Updates/osx-架构/yyyyMM.dd.NNN/
测试版 https://repo.gildata.com:443/artifactory/Release_local/WarrenqF1/Updates-Beta/osx-架构/yyyyMM.dd.NNN/
上传失败时可在手工打包界面补传，保留原有签名和票据。

Sparkle 差分升级

1. 签名打包时，如果缺少 Sparkle，脚本会下载并校验官方发行包，再解压到
   ~/Library/Application Support/WarrenqF1/Sparkle。后续复用此目录中的 bin/BinaryDelta 和 LICENSE。
   使用其他目录时，可设置 MAC_BINARY_DELTA_TOOL 为工具的绝对路径。
   下载、校验或解压失败时会显示原因并继续生成全量包。
   工具的架构须覆盖目标客户端。若发行包根目录没有 LICENSE，设置 MAC_BINARY_DELTA_LICENSE 指向许可证。
   打包脚本会将工具和许可证随新应用分发。已安装的旧版升级器会先通过全量 DMG 获得新版升级器。
2. 请保留当前版本实际发布的已签名 DMG。脚本优先使用 MAC_DELTA_BASE_DMG 指定的文件。
   未指定时，在同架构的 OutputPatchPackage 中查找唯一的 app_v*_to_v<当前版本>.dmg。
   若没有匹配项，脚本会在同级 output 目录按版本、渠道和架构查找首发安装包，例如
   测试版 osx-arm64 的 output/WarrenqF1-beta-1.0.0-osx-arm64.dmg，正式版文件名去掉 -beta。
   若历史升级包匹配到多个文件，或两处都没有匹配项，本次仅生成全量包。
   自定义目录或多份候选文件可通过 MAC_DELTA_BASE_DMG 指定对应架构实际发布的 DMG。
3. 脚本重建新版并验证签名、公证票据。只有差分比全量 DMG 小才会写入清单的 Delta 字段。
   发布时上传完整 DMG 和可选的 *.delta.dmg。归档内的 mac_app_update.json 在测试站和正式站均发布为 <平台>/oss_config.json。
   未匹配基准或差分下载、验签、重建失败时，升级器会继续使用同一清单中的全量 DMG。

手工打包中的签名身份和 notarytool 配置名称会自动保存在本机用户数据目录的
PersonalAgentPlatform/mac-signing-settings.json。未保存过时使用 APPLE_SIGNING_IDENTITY
和 APPLE_NOTARY_PROFILE 环境变量作为初始值。清空输入也会保存。此文件不保存密码、
证书私钥或 notarytool 凭据。证书和凭据仍需事先配置在 Mac 钥匙串中。

公证上传使用 notarytool 的 --no-s3-acceleration，避免依赖 S3 加速端点。
如确认该端点在当前网络不可用，可在启动打包程序之前设置环境变量
APPLE_NOTARY_S3_ACCELERATION=1，改用 Apple 默认的 S3 加速端点。清除变量恢复默认设置。
切换端点前，如上次提交状态不确定，仍需先检查 history，不能自动判断是否适合重新提交。
Mac 仍须能通过 HTTPS 访问 Apple 公证服务和 notary-submissions-prod.s3.us-west-2.amazonaws.com。
装订票据还需要访问 Apple CloudKit。提交成功后等待阶段的暂时性网络错误会重试查询同一提交 ID。
装订失败也会有限次数重试，之后仍会验证票据和签名。
DMG 签好后会保存在发布根目录的 .mac-notary-<标识> 中，提交、等待或装订中断时会打印
resume.json 的路径。继续时使用以下方式，不需要重新发布或签名：

pwsh -File ./package-mac.ps1 -ResumeDmgNotarization '/路径/.mac-notary-<标识>/resume.json' -OutputDirectory '/路径/output'

恢复时用原钥匙串配置，已有提交 ID 则继续等待，否则按唯一上传名称查询 Apple 历史。
只有历史查询成功且找不到对应记录时，显式添加 -RetryDmgSubmission 才会重传同一 DMG。
如需在重传时改用 S3 加速端点，可同时设置 APPLE_NOTARY_S3_ACCELERATION=1。
DMG 在 Apple 接受公证并通过装订和签名验证后才写入输出路径。原有同名 DMG 会保留到新包验证通过。
独立恢复命令只生成公证后的 DMG。升级任务的 mac_app_update.json仍由原发布流程生成。

OnlyOffice 静态资源在安装包中存放在 Contents/Resources/Addin/Office，
Contents/MacOS/Addin/Office 为指向它的相对符号链接，原运行时路径保持不变。
这样避免 codesign 将 9.4.0-develop 等资源目录误认为嵌套代码包。发布目录及
升级差分包的目录结构不变。DMG 使用 ditto 复制应用以保留符号链接和签名。
WarrenqAIEngine/warrenqai 数据也存放在 Contents/Resources 中，原路径使用相对符号链接，
避免 codesign 将 LICENSE 等数据文件当作嵌套代码。签名安装包还会把更新配置、版本清单、
托管程序集及其他发布资源移至 Contents/Resources/PublishedFiles，并在原位置保留
相对符号链接。原生可执行文件和库保留原来的加载路径。资源迁移仅发生在 .app 的临时副本中。

签名时单独签名 WarrenqF1.Updater、WarrenqAILauncher 和主应用，不使用
codesign --deep 签名。先检查 Node、7zz 和包内原生动态库的分发签名。
对未签名或只有有效临时签名（ad hoc）的 7zz 和动态库，在应用临时副本中逐个补签
Developer ID 并添加时间戳。主程序及更新器进程内使用的 Avalonia 原生库、SkiaSharp、
HarfBuzzSharp，以及主程序的 Onigwrap、PDFium，还须满足 Hardened Runtime 的库验证。
这些文件原有分发签名有效、但 Team ID 不同且不是 Apple 签名时，会在临时副本中用
与主程序相同的 Developer ID 重签并再次验证。签名损坏或原正式签名不符合分发要求时停止打包。
清单以外的有效分发签名会保留。Node 可执行文件及 .node 扩展只做校验。
只调整依赖时，可直接从已有暂存目录运行
package-mac.ps1。公证完成后应在 Mac 上验证主应用、更新器和 AI 启动。
