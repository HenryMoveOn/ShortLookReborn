# shortlookReborn-Ai

iOS 17.1.1 / roothide 上的 ShortLook 风格通知横幅：收到通知时用一张全屏模糊 + 大卡片
（应用图标、应用名、标题、正文）替代系统小横幅。SpringBoard tweak + 设置面板。

工作区用外部构建：`apelin/build.sh` 由 `apelin_project_build` 执行，产出一个
`ShortLookReborn.deb`（`ShortLook.dylib`、`ShortLook.plist` 过滤器、
`ShortLookPrefs.bundle`、PreferenceLoader 入口）。

## 构建 / 安装 / 验证
1. `apelin_project_build`（默认 debug；发布用 `configuration: release`，两种 bootstrap 各一次）。
2. `apelin_package_install`，用返回的 `artifact_id` + `artifact_digest`。
3. `apelin_package_confirm_loaded`：`target: SpringBoard`，`respring: true`，靠构造器里的
   `ApelinLoaded <build id>`（os_log，subsystem = 包 id）确认已注入。
4. 视觉验证：`Tools/slnotify.c` 编译成小程序（ldid -S 后运行）执行
   `notify_post("local.apelin.shortlook.test")`，SpringBoard 会显示一张样例横幅，
   这一步绕开开关，用来检查布局与动画。真实通知只能靠给手机发一条通知来验证。

## 代码结构
- `Sources/Tweak.m` — 构造器。运行时枚举 `*NotificationBannerDestination*` /
  `*BannerDestination*` / `*NotificationDestination*` / `*BannerManager*` 类，挑优先级最高的，
  用 `MSHookMessageEx` 挂钩其 `post*` / `present*` 且“返回 void、参数全是对象”的通知方法，
  从 `NCNotificationRequest` 读 sectionIdentifier / content.title / content.message，
  再交给呈现器。同一 identifier 2 秒内只显示一次。
- `Sources/ShortLookCard.m` / `.h` — `SLBannerPresenter` 自建 `UIWindow`（level 10000，
  挂在当前前台 `UIWindowScene`）+ `SLBannerView`（暗色模糊背景、34pt 圆角厚材质卡片、
  96pt 图标、应用名/标题/正文，弹簧入场，自动消失或轻点/上滑关闭）。偏好从
  `CFPreferences` 读，并监听 `<包 id>/changed`。
- `Sources/ShortLookRootListController.m` — 最小 `PSListController` 子类（本地声明该私有类，
  链接用 `-Wl,-undefined,dynamic_lookup` 在 Preferences 进程里解析），加载 `Resources/Root.plist`，
  用 CFPreferences 读写本域并 `notify_post`。
- 资源：`Resources/{Root,Info}.plist`；`Packaging/ShortLook.plist`（只注入
  `com.apple.springboard`）、`Packaging/entry.plist`（设置里的入口）。

## 调试
- 诊断日志：`/private/var/tmp/shortlookReborn.log`，SpringBoard 每次启动时截断，记录候选类、
  跳过的选择器、挂钩结果、每次调用、以及展示内容（含图标尺寸）。用 `shell_run cat` 读。
- 偏好域与包 id 同名（见 `apelin/build.sh` 的 `PKG_ID`）；改包 id 时同时改
  `Resources/Info.plist` 的 `CFBundleIdentifier`。
- 已知取舍：暂时不压制系统小横幅（我们的窗口在它上面盖住），也不读取联系人头像。
