# HAo Live

> 一款 iOS 直播聚合应用：34 个直播平台，一个入口。
> An iOS live-streaming aggregator: 34 platforms, one app.

[![iOS](https://img.shields.io/badge/iOS-17%2B-blue)](https://developer.apple.com/ios/)
[![Swift](https://img.shields.io/badge/Swift-6-orange)](https://swift.org/)
[![License](https://img.shields.io/badge/License-AGPL--3.0-green)](LICENSE)

## 截图

| 直播间 | 热门 | 分区 | 搜索 | 历史 |
|---|---|---|---|---|
| <img src="docs/screenshots/room.jpg" width="180"> | <img src="docs/screenshots/hot.jpg" width="180"> | <img src="docs/screenshots/categories.jpg" width="180"> | <img src="docs/screenshots/search.jpg" width="180"> | <img src="docs/screenshots/history.jpg" width="180"> |

## 功能

- **收藏**：关注的房间网格，实时在线状态，支持按平台筛选、按最近收藏/人气/名称/平台排序
- **热门**：跨平台推荐，一屏看遍各站正在播的房间
- **分区**：按平台浏览分类，每个平台用自己的 logo 和配色
- **搜索**：一次搜遍多站，房间与主播分开出结果
- **历史**：看过的房间自动记录，可一键清空
- **直播间**：竖屏进入，16:9 播放器，画质与线路切换，弹幕浮层，收藏按钮
- **工具箱**：粘贴直播分享链接或短链，直接打开对应房间
- **本地数据**：收藏与历史只存本机，不登录，不上传
- **无启动动画**：打开即主界面

## 安装

### 直接下载

从 [Releases](https://github.com/lauranthao/HAoLive/releases) 下载 `HAoLive.ipa`，用 TrollStore 或自签工具安装。

### 从源码构建

需要 macOS + Xcode 26+：

```sh
git clone https://github.com/lauranthao/HAoLive.git
open HAoLive.xcodeproj
```

首次构建需在 Xcode 里选自己的 Team 签名。最低支持 iOS 17。

## 使用

打开即主界面，底栏五页：收藏、热门、分区、搜索、历史。点任意房间进入直播间；点右上角 `···` 可切换画质、线路、开关弹幕、收藏房间。想看指定主播时，把他的直播分享链接粘贴到设置 → 工具箱里即可打开。

## 支持的平台

34 个，全部匿名接入，无需登录：Bilibili、斗鱼、虎牙、抖音、快手、网易 CC、Twitch、SOOP、YY、AcFun、Picarto、TwitCasting、Missevan、映客、Kilakila、小红书、niconico、微博、SHOWROOM、CHZZK、Kick、LiveMe、TikTok、YouTube、Bigo、PandaLive、FC2、Steam、京东直播、酷狗、百度、六间房、LOOK、17LIVE。

部分平台受服务端或网络限制：YouTube、TikTok 在大陆基本打不开；CHZZK、17LIVE、京东直播的详情接口目前不响应；小红书、TikTok、YouTube、百度仅提供链接跳转。

## 技术

- **语言/界面**：Swift 6，SwiftUI
- **播放器**：mpv（MPVKit 1.1.0-n9.0.2），单一播放引擎；FLV 流内拼接不断流，支持硬件解码开关与租约续期
- **弹幕**：WebSocket / TCP 传输，各站按自有协议解码（TARS、protobuf、STT 等）
- **图片**：封面与头像走缓存加载，带平台 Referer 与重试
- **数据**：收藏、历史、设置只存本机（UserDefaults）

```
Sources/HAoLive/
  App/            入口 + 底栏导航（无启动动画）
  Core/
    Models/       LiveRoom / LivePlatform / LiveCategory / DanmakuItem / PlayQuality
    Sites/        LiveSite 协议 + 34 站适配器 + 注册表 + 合并搜索
    Network/      JSONValue / HTTPClient / ZlibInflate / BinaryCoding / 加密与签名
    Danmaku/      传输层（WS / TCP）+ 各站弹幕编解码
    Player/       mpv 播放服务 + 租约续期 + 弹幕过滤引擎
    Storage/      收藏 / 历史 / 设置（本机）
  Features/       收藏 / 热门 / 分区 / 搜索 / 历史 / 直播间 / 设置
  DesignSystem/   设计 token
  Resources/      Info.plist + Assets
HAoLive.xcodeproj/  Xcode 工程（手写维护，不要重跑 pbxproj 生成器）
```

## 更新日志

- **0.1.0 build 28（2026-11-28）**：弹幕按平台颜色和头衔：飞过的弹幕只显示消息内容，颜色按平台来（B站彩色弹幕、斗鱼颜色、虎牙字体颜色）；弹幕列表里名字按平台颜色显示，斗鱼名字前面加“Lv.N”，粉丝牌带平台渐变色（B站拿牌子原生的颜色，斗鱼/虎牙按等级变色），名字颜色不够清楚时自动调亮或调暗。
- **0.1.0 build 27（2026-11-28）**：分区刷新修了：刷新时接口偶尔回一个空列表，以前直接拿空列表把原来有的数据盖掉，刷一下分区就没了；现在回空就不盖，原来的数据留着，只有第一次加载没数据才显示空。分区和分区里的房间都一样。
- **0.1.0 build 26（2026-11-28）**：壁纸修了：照片改贴在每个页面后面——以前贴在 TabView 后面，被导航栏盖住，选了也不显示；备份导出/导入按 Pure Live 重做：先写进 app 的“备份”文件夹再分享出去，导入用系统文件选择器、读文件不卡界面，一次只能做一个；壁纸前面不加图标；全 app 按钮和开关改成红色；加载更多按钮居中，历史/搜索行的边距和其他页面对齐；更新日志补到 build 26。
- **0.1.0 build 25（2026-11-28）**：直播间新增直播回放：虎牙、斗鱼、哔哩哔哩、SOOP、CHZZK 五个平台的房间里，弹幕面板多一个“直播回放”页签（其他平台没有），点一条回放就在本直播间里播，带进度条、快进快退和回到直播；多分集的回放先选分集再播；斗鱼回放用当天的签名算法取流（已实测能播），B站回放走合集列表，SOOP 和 CHZZK 走官方回放接口。
- **0.1.0 build 24（2026-11-28）**：新增数据备份：设置里导出备份（收藏、历史、搜索记录和设置存成一个 JSON 文件），导入时先校验、再确认，导入后覆盖当前数据；新增壁纸：设置 → 外观 → 壁纸，从相册选一张照片做五个页面的背景（Music 同款做法，带可读性遮罩，直播间里不显示）。
- **0.1.0 build 23（2026-11-28）**：直播间关闭学 Music：下滑关闭，关闭时缩回点开的那张封面（iOS 18 缩放动画，iOS 17 走系统下滑关闭）；播放历史每行加上 16:9 封面；清空历史从顶栏挪到列表底部，齿轮单独留在顶栏；关于页补上检查更新、更新日志、开源许可与致谢的图标；修了在线更新点不开的问题：更新弹层在设置弹层后面，两个弹层在同一个视图上时后面的弹不出来，改成和 Music 一样的顺序（更新在前）。
- **0.1.0 build 22（2026-11-28）**：在线更新做成 Music 那样：app 内就能下 IPA，装了 TrollStore 点一下自动安装，没装就下载 IPA 再分享给签名工具；启动时静默检查，有新版自动弹出来。
- **0.1.0 build 21（2026-11-28）**：抖音弹幕按参照重写（签名、心跳、ACK、双 host）；虎牙弹幕断线自动重连；抖音播放地址加 lease，过期前刷新；直播封面统一 16:9。
- **0.1.0 build 20（2026-11-28）**：搜索修了。虎牙、斗鱼、快手三站的搜索接口全部更新，主播页现在真的按人搜，不再和房间页返回同一份结果。
- **0.1.0 build 19（2026-11-28）**：全屏退出不再黑屏；抖音取流改走 reflow 接口；斗鱼弹幕改走 WebSocket；工具箱支持粘贴分享链接与短链；分区与热门换各站原版 logo；关于页重做；显示数据加了开关。
- **0.1.0 build 18（2026-11-28）**：丢帧修了，渲染更新不再合并丢帧。
- **0.1.0 build 17（2026-11-28）**：诊断 tag 常驻画面，显示解码器与硬件解码开关状态。
- **0.1.0 build 16（2026-11-28）**：播放器只显示最新帧，缓冲恢复 6 秒 / 32MB。
- **0.1.0 build 15（2026-11-28）**：诊断 tag 加上下载速度与丢帧数。
- **0.1.0 build 14（2026-11-28）**：诊断 tag 加上缓冲状态。
- **0.1.0 build 13（2026-11-28）**：渲染上下文修复，GPU 渲染恢复；热门改轮询合并；抖音取流修复。
- **0.1.0 build 12（2026-11-28）**：14 个平台的取流与图片逐站重审；收藏页对齐修复；播放器画面直接显示渲染路径与解码器。
- **0.1.0 build 11（2026-11-28）**：播放器统一为 mpv 单引擎；34 个平台接入；全 app 视觉对齐。
- 更早的版本见 git 历史。

当前版本：**0.1.0 build 28**。

## 许可

本项目采用 [AGPL-3.0](LICENSE) 许可证。第三方开源声明见应用内「设置 → 关于 → 开源许可与致谢」。

## 免责声明

直播内容版权归各平台与主播所有，本应用仅聚合公开的直播信息，不托管、不转存任何音视频内容。播放地址由各平台服务器直接提供。
