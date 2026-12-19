# 🎵 Lazer Kugou Music Plugin (酷狗音乐插件)

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg?style=flat-square)](LICENSE)
[![Version: 0.3.3](https://img.shields.io/badge/Version-0.3.3-brightgreen.svg?style=flat-square)](manifest.json)
[![Lazer 2.1.300](https://img.shields.io/badge/Lazer-2.1.300-orange.svg?style=flat-square)](https://github.com/Sunrise-codes/Lazer/tree/v2.1.300)

[Lazer](https://github.com/Sunrise-codes/Lazer) 跨平台音乐播放器的第三方酷狗音乐 Lua Gateway 插件。

---

## ✨ 特性亮点

- **全能力支持**：
  - **歌曲搜索**：单曲、专辑、歌手多维度搜索与纠错。
  - **高品质音频流**：支持 V5 接口动态解析，标准码率至无损 FLAC 智能降级回退。
  - **逐字动感歌词**：支持酷狗官方 KRC 格式，毫秒级逐字打点平移高亮 (YRC) 与纯净双语中文翻译。
  - **歌曲评论区**：支持歌曲热门与最新评论流、用户头像、发表时间与点赞数浏览。
  - **双重登录**：支持酷狗音乐手机 App **Web 扫码登录**与**手机短信验证码登录**。
  - **个性化推荐**：支持每日推荐歌曲（`homeFeed`）、发现歌单广场与排行榜。
  - 支持同步「我喜欢」、收藏的专辑和订阅歌单。可在「酷狗收藏」插件页搜索并收藏专辑和公开歌单。
  - 支持创建公开或私密的酷狗歌单，也可以直接把歌曲加入自建歌单。加歌后或刷新音乐库时，插件会尝试用首曲的专辑图补上歌单封面。
  - 加歌后打开歌单时，若酷狗返回的曲目仍未同步，插件会短暂复查。自建歌单和「我喜欢」遇到不可用曲目时会继续读取后面的歌曲。
- 插件以 Lua 实现，无需安装额外的原生动态库。

---

## 📸 界面预览 (Preview)

### 🎤 1. KRC 逐字动感歌词与毫秒级高亮 (Word-by-Word Lyrics)
全面支持酷狗官方 KRC 动感歌词协议，毫秒级逐字打点平滑跟随，支持 140+ FPS 满帧丝滑渲染。

![KRC 逐字动感歌词 - 周杰伦《晴天》](docs/images/preview/krc.wordbyword.lyrics/qingtian.lyrics.gif)

#### 🌟 原生三轨歌词支持：原文动感 + 罗马音音译 + 中文双语翻译
全面支持三轨歌词同步解析与渲染，在播放日文/外语曲目时，可同时展现日文原文动感歌词、罗马音音译及中文双语翻译：
![三轨歌词实测 - MIMI / 可不《ハナタバ (花束)》](docs/images/preview/krc.wordbyword.lyrics/mimi.hanataba.lyrics.jpg)

👉 **[点击跳转到酷狗音乐支持逐字歌词的歌曲示范 (包含 10 首各语种与曲风实测)](docs/images/preview/krc.wordbyword.lyrics/README.md)**

### 📻 2. 主页发现与专属电台
深度融合酷狗推荐算法，支持今日限定好歌、私人漫游、心动模式、热门排行榜与电台流。
![主页发现与电台](docs/images/preview/homepage.png)

### 🔍 3. 单曲搜索 (Song Search)
多维度精准检索单曲，快速匹配歌曲、歌手与完整音质信息。
![单曲搜索](docs/images/preview/search.song.iyowa.png)

### 💿 4. 专辑搜索 (Album Search)
支持独立专辑 Tab 检索，呈现完整的唱片发行与专辑详情。
![专辑搜索](docs/images/preview/search.album.lol.png)

### 📑 5. 歌单搜索 (Playlist Search)
检索丰富的公共精选歌单与分类特辑，支持即时浏览与整张试听。
![歌单搜索](docs/images/preview/search.songlist.jaychou.png)

### ❤️ 6. 红心收藏与我喜欢的音乐 (Favorites)
播放器底栏爱心一键点亮与取消，双向秒级无感同步酷狗云端“我喜欢”歌单。
![红心收藏与我喜欢的音乐](docs/images/preview/like.png)

### ☁️ 7. 酷狗云端歌单

登录酷狗后，在 Lazer 切换到酷狗音乐，选择「新建歌单 → 单平台歌单」，填写歌单名并选择「公开·所有人可见」或「仅自己可见」。在酷狗歌曲的菜单里选择「添加到歌单」，可以选已有自建歌单，也可以新建后直接添加。两种操作都会写入当前酷狗账号。

「我喜欢」单独显示，点红心会写入这里。「默认收藏」在歌单列表置顶，可编辑时也能作为加歌目标。普通自建歌单按新建在前显示，订阅歌单只读并保留原有顺序。手动调整过音乐库顺序时，Lazer 会使用保存的顺序。

升级后请彻底退出再启动 Lazer，在「音乐库」点击「刷新歌单」。如果酷狗手机端已经出现刚新建的空歌单，请选中它重新加歌，避免重复创建。

对于缺图或酷狗明确标为自动封面的自建歌单，插件会按歌单详情的显示顺序，取首页第一首有图歌曲的封面。自定义封面保持原样。缺图歌单较多时，可以先打开目标歌单，再点「刷新歌单」。Lazer 2.1.300 已打开的详情页可能仍显示旧图，切换到其他页面后从左侧重新打开即可。

联网失败或登录失效时，Lazer 有同一账号的可用缓存就会保留上次同步的歌单。若歌单没有更新，先恢复联网并刷新资料库，仍提示登录失效时再重新登录。更新插件后若出现网络授权提示，请按需授权。

![自建歌单联动](docs/images/preview/self.create.songlist.png)

### 💿 8. 收藏专辑和公开歌单

1. 登录酷狗，在 Lazer「设置 → 插件页面」打开「酷狗收藏」。
2. 填写关键词，点击「搜索专辑」或「搜索歌单」。选择结果，核对标题和歌手或作者，再点「确认收藏」。
3. 在「音乐库 → 收藏的专辑」点击「刷新」查看专辑，或在音乐库点击「刷新歌单」查看订阅。若显示等待同步，请稍后刷新。

插件暂不提供取消收藏专辑、取消订阅或从普通歌单移除歌曲的操作。

---

## 🗺️ 主页八大卡片与电台接口映射 (Home Cards & Radio Architecture)

Lazer 播放器主页顶部设置了 4 个快捷推荐卡片，中下方设置了【为你创建的电台】流。除【反复聆听】由 Lazer 本地历史驱动外，其余卡片均深度对接了酷狗推荐算法与 OpenAPI。参考 [KugouMusic.NET](https://github.com/Linsxyx/KugouMusic.NET) 的接口实现映射如下：

| 卡片 / 场景 | 位置 | Lazer 宿主契约 | 酷狗接口与 `KugouMusic.NET` 源码映射 |
| :--- | :--- | :--- | :--- |
| **今日限定好歌** | 顶部快捷 #1 | `onDaily` / `homeFeed.daily` | `POST /everyday_song_recommend` ([`RawDiscoveryApi.cs` L108](https://github.com/Linsxyx/KugouMusic.NET/blob/master/src/Libraries/KuGou.Net/Protocol/Raw/RawDiscoveryApi.cs#L108)) |
| **私人漫游** | 顶部 #2 / 电台 #1 | `onFm` / `radio.personal` | `POST /v1/rcmd_list` ([`RawFmApi.cs` L13](https://github.com/Linsxyx/KugouMusic.NET/blob/master/src/Libraries/KuGou.Net/Protocol/Raw/RawFmApi.cs#L13)) |
| **心动模式** | 顶部 #3 / 电台 #3 | `onHeart` / `radio.heart` | `POST /everyday_style_recommend` ([`RawDiscoveryApi.cs` L131](https://github.com/Linsxyx/KugouMusic.NET/blob/master/src/Libraries/KuGou.Net/Protocol/Raw/RawDiscoveryApi.cs#L131)) |
| **反复聆听** | 顶部快捷 #4 | `onReplay` / `playQueue.recent` | *客户端本地回放队列* ([`home_pages.dart` L269](https://github.com/Sunrise-codes/Lazer/blob/v2.1.300/lib/ui/home_pages.dart#L269)) |
| **红心随机** | 电台专栏 #2 | `onLiked` / `collections.liked` | `POST /v4/get_list_all_file` ([`RawPlaylistApi.cs` L122](https://github.com/Linsxyx/KugouMusic.NET/blob/master/src/Libraries/KuGou.Net/Protocol/Raw/RawPlaylistApi.cs#L122)) |
| **歌手电台** | 电台专栏 #4 | `onArtist` / `radio.artist` | `POST /kmr/v1/audio_group/author` ([`RawArtistApi.cs` L179](https://github.com/Linsxyx/KugouMusic.NET/blob/master/src/Libraries/KuGou.Net/Protocol/Raw/RawArtistApi.cs#L179)) |

### ⚙️ 核心卡片机制与流转说明

> **1. 今日限定好歌 (`onDaily`)**  
> 基于已登录用户的长期听歌历史与画像，由酷狗算法引擎动态下发 30 首私人专属日推曲目。在 Lazer 中点击该卡片将自动拉取并呈现为完整的每日推荐虚拟歌单。

> **2. 私人漫游 (`onFm`)**  
> 对应酷狗私人 FM 模式。根据当前听歌上下文进行不间断智能切歌，支持无限下拉与连续流式预加载，适合沉浸式无尽探索。

> **3. 心动模式 (`onHeart`)**  
> 风格雷达推荐，拉取与用户收藏偏好高契合度的相似风格曲目，融合用户已知偏好与算法拓展。

> **4. 反复聆听 (`onReplay`)**  
> **纯客户端本地闭环**：无需发起任何网络请求，Lazer 直接从本地播放历史记录中拉起最近播放列表并循环起播。

> **5. 红心随机 (`onLiked`)**  
> 通过 `/v4/get_list_all_file` 接口读取云端「我喜欢」歌单，随后在客户端随机打乱起播。

> **6. 歌手电台 (`onArtist`)**  
> 智能提取当前播放曲目的歌手 ID 或歌手名，通过 `/kmr/v1/audio_group/author` 流式获取该歌手的热门歌曲及曲风关联曲目，自动生成该歌手的专属电台。

> **7. 用户资料与头像静默刷新机制**  
> 每次 Lazer 宿主拉起会话校验（`checkSession`）时，插件通过 [`RawUserApi.cs` (L69-L99)](https://github.com/Linsxyx/KugouMusic.NET/blob/master/src/Libraries/KuGou.Net/Protocol/Raw/RawUserApi.cs#L69-L99) 的 `/v7/get_all_list` 接口，自动静默比对酷狗云端的最新 `create_user_pic` 与 `list_create_username`，若手机端修改了头像或昵称将自动写回本地 `storage.json`，实现无感热同步。

---

## 📦 安装使用指南

### 🛒 方法一：通过官方插件市场安装

酷狗音乐插件现已正式收录于 Lazer 官方插件市场：
1. 打开 **Lazer** 播放器，进入 **设置 -> 插件管理 -> 插件市场**。
2. 在市场中找到或搜索 **“酷狗音乐”** (`lazer.kugou`)。
3. 点击 **安装** 或 **更新**，按提示启用插件并允许访问酷狗音乐。
4. 在播放器音源切换列表选择 **酷狗音乐** 即可尽情聆听。

### 📥 方法二：通过 ZIP 本地导入

1. 前往本仓库的 [Releases](../../releases) 页面，下载最新的 `lazer.kugou.zip`。
2. 打开 **Lazer** 播放器，进入 **设置 -> 插件管理**。
3. 点击 **导入 ZIP 插件**，选择下载好的 `lazer.kugou.zip`。
4. 启用插件后，在播放器音源切换列表即可选择 **酷狗音乐**！

---

## 🛠️ 本地构建与打包

项目内置了 Node.js 一键校验与打包脚本：

```bash
# 校验清单并打包为 dist/lazer.kugou.zip，同时输出 SHA-256 和 plugins.json 片段
node tools/build.js
```

---

## 💖 鸣谢与致敬

- [Sunrise-codes/Lazer](https://github.com/Sunrise-codes/Lazer) 为插件提供宿主、网关和 Lua 运行时。
- [Linsxyx/KugouMusic.NET](https://github.com/Linsxyx/KugouMusic.NET) - 极其规范、完善的开源酷狗音乐客户端（MIT），其协议逆向实现为本项目提供了坚实的基础支撑。

---

## 📄 许可证

本项目遵循 MIT 协议开源。仅供技术学习与交流使用，音频版权归酷狗音乐及相关版权方所有。
