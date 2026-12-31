# Lakelight

按当地日出日落，自动切换 macOS 自带的太浩湖（Lake Tahoe）航拍动态壁纸：清晨、白天、黄昏、夜晚四个场景。附带一个 SwiftUI 小面板，用来查看今天的切换计划和控制开关。

## 工作方式

- 默认由外部调度器监听唤醒、时钟变化和切换时间。关闭最后一个窗口后应用退出，定位和过渡仅按需运行。
- 运行脚本提供 `--status`（enabled 或 paused）、`--enable`、`--disable`、`--automatic`（遵守暂停）、`--apply`（手动应用）、`--schedule-only` 和 `--next-change`（Unix 时间戳）。开关保存在自己的状态目录，暂停时存在 `paused` 文件。
- 开关和时间表变更分别发送 Darwin 通知 `local.lakelight.<uid>.automation` 和 `local.lakelight.<uid>.schedule`。监听方收到后重新查询。没有调度器时仍可手动应用。
- 每天第一次运行时，脚本根据位置向 sunrise-sunset.org 获取日出日落时间，生成当天的时间表：
  - 清晨 = 日出
  - 白天 = 日出 + 2.5 小时
  - 黄昏 = 日落 − 75 分钟
  - 夜晚 = 日落 + 45 分钟
- 获取不到位置或日出时间时，改用固定的备用时间（06:00 / 10:00 / 17:00 / 20:00），并在之后的每次检查中重试。时区变化（例如出行）后也会重新计算。
- 每次检查都会核对系统当前的壁纸配置，只在需要换场景时才写入，写入前会备份配置（最多保留 10 份）。
- 换场景时淡入淡出：Lakelight 先把新场景的画面（桌面静止时显示的就是视频第一帧）盖在旧壁纸上淡入，在下面重启 WallpaperAgent，等新壁纸画好再淡出，全程约 4 秒。只在壁纸层之上、桌面图标和小组件之下，不挡操作。Lakelight 不在时直接切换；设置 `LAKELIGHT_NO_CROSSFADE=1` 可以关掉。
- 默认使用 macOS 系统定位，不根据代理出口的 IP 判断位置。首次打开 App 时授权；后台通过同一个 App 的无窗口定位模式更新，坐标超过 24 小时或系统时区变化后重新定位。后台不会弹出授权提示。
- 系统定位失败或超时（20 秒）时，沿用最近保存的可信坐标；没有坐标时使用固定备用时间，之后继续重试。手动输入的位置保持固定，不会被自动定位覆盖。
- 「更改位置 › IP 定位（受 VPN 影响）」是手动可选项。升级后旧的 IP 时间表自动失效；已有手动坐标保留。切换定位方式或坐标后，会重新计算时间表。

## 安装

需要 macOS 13 以上，以及带 `actool` 的 Xcode（用来编译图标）。

```bash
./install-tahoe-time-wallpaper.zsh   # 安装运行脚本并清退旧定时和唤醒任务
./build-app.zsh                      # 编译 Lakelight.app 并安装到 ~/Applications
```

独立使用时可选 `./install-tahoe-time-wallpaper.zsh --standalone [秒数 [纬度 经度]]`，由 launchd 定时执行一次性检查，默认间隔 600 秒。使用外部调度器时无需启用此选项。

改了脚本或 App 以后，重新运行 `./build-app.zsh` 即可，它会同时同步后台实际运行的那份脚本。

## 卸载

```bash
./uninstall-tahoe-time-wallpaper.zsh
rm -rf ~/Applications/Lakelight.app
```

## 文件

| 路径 | 内容 |
|---|---|
| `tahoe-time-wallpaper.zsh` | 后台切换脚本 |
| `app/` | Lakelight 的 SwiftUI 源码和图标（浅色显示太阳，深色显示月亮） |
| `tests/` | 脚本与时间表逻辑的测试，运行 `zsh tests/run.zsh` |
| `~/Library/Application Support/wallpaper-rotator/` | 后台实际运行的脚本副本 |
| `~/.local/state/wallpaper-rotator/` | 当天时间表、保存的位置、壁纸配置备份 |
| `~/Library/Logs/tahoe-time-wallpaper.log` | 日志，只在切换时写入，超过 256 KB 自动截短 |

## 已知情况

- 四段太浩湖视频由系统下载，存放在 `~/Library/Application Support/com.apple.wallpaper/aerials/videos/`。系统有时会把它们当作缓存清理掉，这时桌面会退回到 Golden Gate。在“系统设置 › 墙纸”里重新选一次太浩湖场景，或重新下载对应的 `.mov` 即可恢复。
- 休眠期间不会切换。唤醒后的检查时间取决于外部调度器或独立定时任务。
- 本工具直接修改系统的壁纸配置文件（`com.apple.wallpaper/Store/Index.plist`），这不是公开接口，未来的 macOS 版本可能需要调整。
