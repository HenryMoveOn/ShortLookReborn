# shortlookReborn-Ai

iOS 17.1.1 / roothide 上的 ShortLook 风格通知横幅：设备熄屏/锁屏时收到通知，用一张纯黑背景
上的大卡片（应用图标、应用名、标题、正文）替代系统小横幅。SpringBoard tweak + 设置面板。

工作区用外部构建：`apelin/build.sh` 由 `apelin_project_build` 执行，产出一个
`ShortLookReborn.deb`（`ShortLook.dylib`、`ShortLook.plist` 过滤器、
`ShortLookPrefs.bundle`、PreferenceLoader 入口）。

## 构建 / 安装 / 验证
1. `apelin_project_build`（默认 debug；发布用 `configuration: release`，两种 bootstrap 各一次）。
2. `apelin_package_install`，用返回的 `artifact_id` + `artifact_digest`。
3. `apelin_package_confirm_loaded`：`target: SpringBoard`，`respring: true`，靠构造器里的
   `ApelinLoaded <build id>`（os_log，subsystem = 包 id）确认已注入。
4. 视觉验证：设置 ▸ ShortLook Reborn ▸「预览横幅」（bundle `notify_post` `<包 id>.test`），
   或 `icli url open "prefs:root=com.moveon.shortlookreborn"` 直达面板。预览与下面的 `.test`
   走 `forced:YES`，绕开开关和锁屏判定，任何时候都能弹。
5. 熄屏判定验证（debug 构建，定时器每 3 秒检查一次真实根下的文件）：
   - `touch /private/var/tmp/shortlookReborn.gate`：走真实判定（开关 + 熄屏/锁屏），
     解锁使用中会记 `[banner] skipped, screen in use`，熄屏时正常弹出。
   - `touch /private/var/tmp/shortlookReborn.test`：强制弹一张样例横幅，只看布局。
   - `touch /private/var/tmp/shortlookReborn.wake`：先 `turnOnScreenFullyWithBacklightSource:1`
     点亮屏幕，1.2 秒后走真实判定弹样例卡片，几秒后自动关闭并熄屏——一条命令跑完
     「点亮→黑卡片→超时→熄屏」整圈，不用真发通知（屏幕会亮约 5 秒）。
   - `touch /private/var/tmp/shortlookReborn.power`：只走熄屏路径，查背光是否真灭。
   注意 bootstrap shell 里真实根是 `/rootfs`，所以从 `shell_run` 写这些文件要用
   `/rootfs/private/var/tmp/…`，而 tweak 自己写的是 `/private/var/tmp/…`。
6. 真实通知只能靠给手机发一条通知来验证。
   注意：`Tools/slnotify.c` 那类自编译小程序在本机跑不起来（`ldid` 签名后仍 exec 失败：
   Bad executable / exit 137），所以测试一律走上面的触发文件与按钮。

## 代码结构
- `Sources/Tweak.m` — 构造器。运行时枚举 `*NotificationBannerDestination*` /
  `*BannerDestination*` / `*NotificationDestination*` / `*BannerManager*` 类，挑优先级最高的，
  用 `MSHookMessageEx` 挂钩其 `post*` / `present*` 且“返回 void、参数全是对象”的通知方法，
  从 `NCNotificationRequest` 读 sectionIdentifier / content.title / content.message，
  再交给呈现器。同一 identifier 2 秒内只显示一次。
- `Sources/ShortLookCard.m` / `.h` — `SLBannerPresenter` 自建 `UIWindow`（level 10000，
  挂在当前前台 `UIWindowScene`）+ `SLBannerView`（纯黑不透明背景、34pt 圆角厚材质卡片、
  96pt 图标、应用名/标题/正文，弹簧入场，自动消失或轻点/上滑关闭）。偏好从
  `CFPreferences` 读，并监听 `<包 id>/changed`。
  - 关闭有两条路：轻点/上滑 → `teardownBannerByUser:YES`，`removeCard` 立刻把卡片收掉、
    不碰背光，屏幕停留在锁屏上；等到显示时长 → `teardownBannerByUser:NO`，若这张卡片来自
    熄屏（`_presentedWhileAsleep`）就**先**调 `SLPutDisplayToSleep()` 开始淡出，卡片留在
    屏幕上 0.6 秒后才拆。顺序反过来（先拆卡片再淡出）会露出一帧亮着的锁屏，看起来像
    「结束前先亮一下再黑屏」。
  - 熄屏走 `SBBacklightController` 的 `_startFadeOutAnimationFromLockSource:`（传 1，侧键源），
    实测 1.2 秒内变成 `screenOn=0 backlightState=4`，SpringBoard 不动。**不要**直接调
    `setBacklightState:source:` 传 0：实测抛异常把 SpringBoard 打进安全模式。
    `SBScreenSleepCoordinator` 有 `sleepAndLockUIFromSource:`，但它没有 sharedInstance
    （init 要一串参数），拿不到实例；`SBLockScreenManager _relockUIForButtonlikeSource:`
    只锁屏不熄屏。
  - 只在“睡着”时显示：`SLReadDeviceState()` 一次读 `SBBacklightController.screenIsOn`、
    `SBLockScreenManager.isUILocked` 与 `isLockScreenVisible`、`SBLockStateAggregator.lockState`
    （`objc_msgSend` 调私有类），背光灭或任一信号显示锁屏即算睡着。真实通知会先把屏幕点亮，
    到了挂钩处实时状态已经变成“醒着”，所以另外记两个时刻：最后一次看到睡着的时刻（由
    `com.apple.springboard.hasBlankedScreen` / `lockstate` 两条 Darwin 通知和 0.5 秒定时器更新，
    熄屏时定时器会被系统拖慢，靠通知才准）和最后一次“熄屏→点亮”的时刻；8 秒内有睡眠采样、
    或 12 秒内刚被点亮，都按睡着处理。
    解锁使用中交回系统横幅。
  - 图标：`+[UIImage _applicationIconImageForBundleIdentifier:format:scale:]` 逐个试
    format 0…12 取最大者，`format=11` 才是 176pt 大图（2/10 只有 64pt），结果按 bundle 缓存。
- `Sources/ShortLookRootListController.m` — 最小 `PSListController` 子类（本地声明该私有类，
  链接用 `-Wl,-undefined,dynamic_lookup` 在 Preferences 进程里解析），加载 `Resources/Root.plist`，
  用 CFPreferences 读写本域并 `notify_post`。
- 资源：`Resources/{Root,Info}.plist`；`Packaging/ShortLook.plist`（只注入
  `com.apple.springboard`）、`Packaging/entry.plist`（设置里的入口）。

## 设置面板入口
`Packaging/entry.plist` 装到 `@PREFIX@/Library/PreferenceLoader/Preferences/ShortLookPrefs.plist`。
`entry.bundle` 必须是不带 `.bundle` 的 bundle 文件名（`ShortLookPrefs`），并在 bundle
`/Library/PreferenceBundles/ShortLookPrefs.bundle` 里带可执行文件 `ShortLookPrefs`、
`Info.plist`（`NSPrincipalClass` = `ShortLookRootListController`）、`Root.plist`。
需要 `isController` = true，`detail` 写入口类名。只有 respring（或重启设置）后设置才会重新读入口。

## 调试
- 诊断日志：`/private/var/tmp/shortlookReborn.log`（bootstrap shell 里是
  `/rootfs/private/var/tmp/shortlookReborn.log`），SpringBoard 每次启动时截断，记录候选类、
  跳过的选择器、挂钩结果、每次调用、屏幕状态（`[state] backlight=… locked=…`）、
  图标格式探测以及展示内容。
- 偏好域与包 id 同名（见 `apelin/build.sh` 的 `PKG_ID`）；改包 id 时同时改
  `Resources/Info.plist` 的 `CFBundleIdentifier`、`ShortLookCard.m` 的 `SL_TEST_NOTE`。
- 设置面板日志：`/private/var/tmp/shortlookReborn.prefs.log`（Preferences 进程写）。面板空白时
  先读它：会打印 controller 类、bundle、`loadSpecifiersFromPlistName` 的条数与每次交互。
  注意 PSListController 的表格直接读私有 `_specifiers` ivar，子类加载后必须用 KVC 写回去，
  只返回自己的数组会得到空白页。
- 设置行图标：`bash apelin/make-icon.sh Resources` 生成 `icon.png`/`@2x`/`@3x`（29pt，纯 bash
  手写 PNG：未压缩 zlib 块 + CRC32/adler32）。设备上没有 awk，也没有能跑起来的自编译程序。
  生成后用 `bash apelin/check-icon.sh Resources` 校验并打印像素预览——PNG 坏掉时设置里只表现为
  空白行，看不出是图标没解码（当初就是把 zlib 块长度写成了十进制文本，而且不能用
  `printf -v _`：bash 每条命令后都会把 `_` 重置成最后一个参数）。
- 已知取舍：暂时不压制系统小横幅（我们的窗口在它上面盖住），也不读取联系人头像。
