# Lakelight

太浩湖有四幅壁纸。清晨、白天、黄昏、夜晚，各用一幅。换景的钟点跟着当地的日出日落走。

## 安装

先在 Mac 的「系统设置 → 墙纸」里下载四段太浩湖航拍视频。运行脚本需要可用的 `/usr/bin/python3`。若系统提示安装命令行开发者工具，请先完成安装。

从 [Releases](https://github.com/Smartin524/lakelight/releases/latest) 下载 Apple 芯片版，解压后将 `Lakelight.app` 放进个人目录的 `~/Applications`。升级前先退出旧版。打开终端，进入解压目录，按下表运行一条命令。

| 使用方式 | 安装命令 |
| --- | --- |
| 独立使用，每 10 分钟检查一次 | `./install-tahoe-time-wallpaper.zsh --standalone` |
| 已有外部调度器，或只需手动切换 | `./install-tahoe-time-wallpaper.zsh` |

安装脚本会部署运行脚本并撤下旧的定时和唤醒任务。独立模式可以在 `--standalone` 后指定检查间隔（秒）。关闭窗口后应用退出，两种模式均无需常驻应用。

如从源码构建，需要 macOS 13 或更高版本和带 `actool` 的 Xcode。运行 `./build-app.zsh` 编译并安装应用，再选择上表中的调度方式。运行 `zsh tests/run.zsh` 可执行测试。

## 使用

打开 `~/Applications/Lakelight.app` 查看今天的时间表、设置位置和暂停或恢复自动切换。首次使用系统定位时请允许定位。应用会按位置向 sunrise-sunset.org 查询日照时间，查不到就用固定时刻。

| 场景 | 切换时刻 | 备用时刻 |
| --- | --- | --- |
| 清晨 | 日出 | 06:00 |
| 白天 | 日出后 2 小时 30 分 | 10:00 |
| 黄昏 | 日落前 75 分钟 | 17:00 |
| 夜晚 | 日落后 45 分钟 | 20:00 |

脚本会修改系统墙纸配置，切换前自动备份，最多保留 10 份。位置、时间表和备份保存在 `~/.local/state/wallpaper-rotator/`。要撤下定时任务，运行 `./uninstall-tahoe-time-wallpaper.zsh`。

## 外部调度

调用 `~/Library/Application Support/wallpaper-rotator/tahoe-time-wallpaper.zsh`，每次命令完成后退出。

- `--status` 返回 `enabled` 或 `paused`，`--enable` 和 `--disable` 切换开关。
- `--automatic` 遵守暂停状态，`--apply` 手动应用当前场景。
- `--schedule-only` 更新时间表，`--next-change` 返回下一次切换的 Unix 时间戳。
- 开关或时间表改变时，分别发送 Darwin 通知 `local.lakelight.<uid>.automation` 和 `local.lakelight.<uid>.schedule`。监听方收到后重新查询状态和时间。

[历史版本说明](https://github.com/Smartin524/lakelight/blob/9ccb4f492dc83d419bba7b33f35a6ce61f674714/README.md)
