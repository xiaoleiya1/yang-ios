# YANG iOS App

全原生界面，不依赖网页：首页、通知、远程控制、网盘、后台、本地设置
都是 SwiftUI 原生页，直接走服务器接口（https://113.44.75.227）。
没有 WebView，没有 JS 桥。

## 结构
- `YangApp/HomeView.swift` / `HomeStore.swift`：原生首页（胶囊、
  卡片、工具入口）与通知记录。
- `YangApp/RemoteView.swift` / `RemoteSession.swift`：远程控制
  （日常控制中心，唯一归属）。中继
  `wss://113.44.75.227/tools/remote/ws`（主人免密连接、JPEG 帧、
  触摸控制、安卓返回/主页/最近、Windows 键盘与快捷键）、局域网
  直连（Bonjour `_yang._tcp` 发现 + 原生 WS）、在线设备、First
  实时状态、安卓控制与投屏开关、分享链接创建/管理。
- `YangApp/DriveView.swift`：网盘。`/tools/drive/api/` 列表、
  文件夹、搜索、分片上传、预览（图片/视频/音频/PDF/文本/
  Office 文本/压缩包）、下载、分享/直链、回收站、加密。
- `YangApp/AdminView.swift`：后台（唯一后台，无网页版），只管
  硬性设置：概览/安卓通知规则/网盘限制与日志/常驻提醒/YANG/
  服务器与安全（含锁屏密码、接口清单）。日常控制在远程页、
  本机偏好在设置、相册备份在网盘，后台不重复、不放测试项；
  每次进入先面容验证，密码只用于本机配对。
- `YangApp/AgentControlView.swift`：First 实时状态、安卓控制
  （画面手动开关默认关、关时只剩一行、流量/帧率、点按滑动输入
  按键解锁）只在远程页；锁屏密码设置只在后台「安全」。
- `YangApp/PhotoBackupView.swift`：相册自动备份到网盘
  （增量去重、状态计数、清除已备份需服务器复核+二次确认）。
- `YangApp/Approvals.swift`：全局 toast。通知配对通道已删除，
  配对在远程页右上角 + 输四位码，面容验证后批准。
- `YangApp/YangAPI.swift`：统一接口与认证。iOS 设备 token 存
  UserDefaults `yang-device-token`，所有请求以 Bearer 携带；
  服务器后台/网盘/远程接口只认这个令牌，无 web session。
- `YangApp/HonorView.swift`：荣耀工作台单页融合（顶部经营概览：
  今日销售滑卡/销售排名/本月明细/库存/成本，本地 store 计算 +
  预留 `/api/honor/store/analysis` 容错升级；下方知识库看书章节，
  条目增删改走云端 `/api/honor/catalog`，门店数据走
  `/api/honor/store`；右上固定专属上传链接 + 日报表产出）。
- `YangApp/SettingsView.swift`：本地设置（沉浸、常亮、保活、
  权限、检查更新）。
- `YangApp/PushManager.swift` / `KeepAliveManager.swift`：推送
  轮询与后台保活（无付费开发者账号，无 APNs 锁屏推送）。
- `YangWidget/`：桌面小组件（通知记录）。
- `YangKeyboard/`：YANG 键盘扩展（com.yang.workbench.keyboard，
  6.2 微信式浅灰白键 UI：默认九宫格 T9，可切 26 键拼音/英文
  （键盘选择持久化）；左上展开 4×2 功能面板；工具栏白色圆形
  图标默认语音/表情/剪贴板，可在定制工具栏勾选增减；
  长按空格录音松手上屏；数字符号/表情/剪贴板/常用语/
  手写找字/语音，高度/单手/悬浮样式，深链跳 yang:// 各页）。
  启用：系统设置 → 通用 → 键盘 → 添加「YANG键盘」并开完全访问；
  主 App 设置 → YANG 键盘有引导与语音授权。

扫码登录已取消，App 内无扫码入口。推送深链（`/tools/remote/#pair=…`
旧配对链接落远程页输码、`yang://admin`、首页）映射到对应原生页，
不加载网页。远程设备认定优先同局域网 ADB 直连，状态标注
ADB/无障碍/中继。

## 离线语音模型（按需下载）
模型不进安装包：设置 → YANG 键盘 → 离线语音模型，二选一下载到
App Group 共享容器 `VoiceModels/`，键盘扩展读取（需完全访问）。
- SenseVoiceSmall INT8 约 230 MB：准确率最高，中英日韩粤，
  非流式带标点；官方 SHA-256 强制校验。
- Zipformer Small CTC 中文 INT8 约 27 MB：流式边说边出字；
  首次下载记录大小+SHA-256 清单，之后校验比对清单。
下载前查可用空间（模型×1.15+50 MB），逐文件 .part 落盘、
校验通过才改名，可取消/校验/删除/切换。未下载时键盘语音
走系统识别兜底并如实标注。推理运行时（sherpa-onnx
xcframework）接入点在 `YangApp/VoiceModels.swift` 的
`OfflineVoiceEngine`，未接入前不假装离线识别。

## 构建 IPA
iOS 应用必须用 Apple 证书签名才能装到 iPhone，服务器是 Linux，
没有 Xcode，无法直接产出可安装的 IPA。两条路：

1. GitHub Actions（已配好 `.github/workflows/build-ipa.yml`）：
   把 `ios/` 推到 GitHub 仓库，手动运行 workflow，下载未签名
   IPA，再用 AltStore / Sideloadly 用自己的 Apple ID 签名安装
   （免费账号 7 天续签一次）。
2. 有 Mac 时：`brew install xcodegen && cd ios && xcodegen generate
   && open YangApp.xcodeproj`，选自己的 Team 直接装到手机。

## 发布版本规则
每次发布必须递增 MARKETING_VERSION 和 CURRENT_PROJECT_VERSION（App 与 Widget 同步），并同步服务器 update_ios.json 版本号，否则软件内更新不提示。
