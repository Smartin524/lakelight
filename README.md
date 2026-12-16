# Lakelight

太浩湖有四幅壁纸。清晨、白天、黄昏、夜晚，各用一幅。换景的钟点跟着当地的日出日落走。

## 安装

先在 Mac 的「系统设置 → 墙纸」里下载四段太浩湖航拍视频，再运行：

```sh
./install-tahoe-time-wallpaper.zsh
./build-app.zsh
```

打开 `~/Applications/Lakelight.app` 查看今天的时间表。应用会按位置向 sunrise-sunset.org 查询日照时间，查不到就用固定时刻。

脚本会修改系统墙纸配置。要撤下定时任务，运行 `./uninstall-tahoe-time-wallpaper.zsh`。

[详细说明（原版）](https://github.com/Smartin524/lakelight/blob/9ccb4f492dc83d419bba7b33f35a6ce61f674714/README.md)
