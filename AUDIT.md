# v1.8 深度核查清单（两轮）
## 第一轮逐文件
- HQViews: 主题/字体、切号隔离(WKWebsiteDataStore per slot UUID)、新增删除改名、额度 team.json、填码 JS、统一账号钥匙串、Passkey、原生模块、骨架屏/缓存、断网错误页
- ZC/FU 原生模块: 沿用已对齐版，查强解包/空数组
- Info.plist: 修复嵌套错误，FaceID/相册权限，版本1.8.0
## 发现并修复
1. Info.plist CFBundleIcons 嵌套错位
2. 计算器 NSExpression 崩溃风险 -> 自写安全解析器；大数 Int 溢出
3. 团队成员重名字典崩溃 -> uniquingKeysWith
4. 签名倒计时强解包 -> 安全默认
5. 伴侣消息重复 id -> enumerated
6. 切号删空后复活 -> 区分未存/存空
7. 一键登录密码含引号 JS 注入 -> JSON 转义
8. 智仓规格 rows 空数组 rows[0] -> 非空守卫
9. logo 非透明底 -> 全部透明底
10. 网页断网白屏 -> 错误页+骨架屏+缓存策略
## 第二轮复查
- 强解包仅剩固定 URL/系统目录，安全
- 空数据: 团队/记录/账本/2FA/自定义空间均有空态
- 隔离: Muse槽0-26+新增、WhatsApp槽500+、代码仓槽900，UUID 独立不串
- 登录态: 统一账号钥匙串+FaceID，一键填入；Passkey 服务端未配关联域名时如实报错给替代
- 待真机: 切号登2号不串、FaceID、Passkey、填码、原生模块、主题字体
