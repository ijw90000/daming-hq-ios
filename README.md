# 大明总部 iOS
一个 App 装全部大明产品：智仓管家/油管家原生嵌入，其余产品网页嵌入，团队额度页。
未签名 IPA，Sideloadly/SideStore 自签，7 天续签只签这一个。

## v1.8.1 完美版优化
- 主题切换（深蓝金/浅色/深色）+ 字体大小（小/标准/大/特大），我的页设置
- 修复 Info.plist 嵌套错误；产品 logo 全部透明底
- 新增工具箱（原生计算器/换算/时间戳）、生活记录（原生本地）、Muse发布页、团队额度墙
- 网页打开失败友好提示；Face ID 解锁开关；续签本地通知提醒
- 合照待晴晴27人锁脸正式版替换；Peter影音为晴晴账号 Muse 空间 huang-guo-duan-ju、无公开链接，v1.9.13 已移除姐妹空间占位卡；产品空间无链接条目不下发不显示

## 发版流程（更新中心清单）
1. 升版本号（HQ_VERSION + 主App/小组件 Info.plist 一致）
2. 推远端触发云构建，下载 artifact IPA 拆包自验后放 dist/ 入仓
3. 同步改根目录 version.json（version/build/notes/publishedAt），App 内检查更新读它
4. 源码入私有仓 + 总部署名回读
