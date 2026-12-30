<div align="center">

<img src="assets/icon.png" width="112" alt="">

### Flux

把 AI 中转站的用量和余额放在 Mac 桌面上<br>
<sub>AI relay usage and balance on your Mac desktop</sub>

[![下载](https://img.shields.io/badge/下载-macOS_14+-4597f6?style=flat-square&labelColor=2a3140)](https://github.com/SS1XTEEN/flux/releases/latest)
[![支持](https://img.shields.io/badge/支持-Sub2API_·_New_API_·_One_API-a1cafa?style=flat-square&labelColor=2a3140)](#支持的中转站)
[![许可证](https://img.shields.io/badge/许可证-MIT-ae91df?style=flat-square&labelColor=2a3140)](LICENSE)

<a href="#安装">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/hero-dark.png">
    <img src="assets/hero-light.png" width="880" alt="一张 Flux 卡片，显示某个中转站今天的消费、Token、余额、输入输出和缓存命中率">
  </picture>
</a>

</div>

## 特点

- **一张卡片，一个中转站。** 最多八张，可以随时添加和删除。一个站可以放多个 API，看合计，也能单看某一个。今日、昨日、近 7 天、本月、累计，点一下就能切换。
- **该看的都在上面。** 消费、Token、余额、请求数、缓存命中率，每 5 分钟同步一次。三色条显示缓存、输入、输出各占多少。
- **不确定的数字会直说。** 太久没同步标「旧」，合计不完整标「部分」，站点没给的显示「—」，不会用 0 顶替。
- **原生，而且很小。** 用 SwiftUI 写成，没有第三方依赖，安装包约 1 MB。

<table>
  <tr>
    <td width="50%"><img src="assets/desktop-front.jpg" alt="桌面上的两张 Flux 卡片：主力站和备用站，彩色，显示今日消费、Token、余额和缓存命中率"></td>
    <td width="50%"><img src="assets/desktop-behind.jpg" alt="其他窗口在最前时，同样两张卡片自动变淡成单色"></td>
  </tr>
  <tr>
    <td align="center"><sub>桌面在最前</sub></td>
    <td align="center"><sub>其他窗口在最前时，自动变淡</sub></td>
  </tr>
</table>

## 安装

需要 macOS 14 或更新版本，Apple 芯片和 Intel 都支持。

1. 从 [Releases](https://github.com/SS1XTEEN/flux/releases/latest) 下载 `Flux.zip`，解压后把 Flux 拖进「应用程序」。
2. 打开 Flux。第一次会被系统拦下，按下面的说明允许一次。
3. 在设置里选一张卡片，先填「接口地址」，再添加 API 密钥。
4. 在桌面上右键，选「编辑小组件」，搜索 Flux，把卡片拖到桌面。

> [!NOTE]
> **第一次打开需要手动授权。** Flux 没有购买 Apple 的开发者签名，所以系统会提示无法验证。点「完成」，再到「系统设置 › 隐私与安全性」底部点「仍要打开」，用密码或触控 ID 确认。每次下载新版本后做一次就行；自己从源码构建则没有这一步。

## 支持的中转站

支持 **[Sub2API](https://github.com/Wei-Shaw/sub2api)**，以及 **New API、One API** 和它们的分支（One Hub、Done Hub 等）。

| 中转站 | 能看到 | 使用的接口 |
| --- | --- | --- |
| Sub2API | 全部数据 | `/v1/usage` |
| 只提供余额接口的站点 | 余额和累计消费 | `/v1/user/balance` |
| New API、One API、One Hub、Done Hub 及其分支 | 余额和累计消费 | `/v1/dashboard/billing/*`、`/api/status` |

不确定自己的站用的是哪种，直接添加就行。Flux 会自动识别，识别不了时，设置里会写明原因。想要支持更多系统，欢迎[提 issue](https://github.com/SS1XTEEN/flux/issues)。

New API 一类的站点，用 `sk-` 密钥查不到今日、昨日等分时数据，这些时段显示「—」，卡片右下角标「仅余额」。另外要知道：

- 余额是**这个密钥的剩余额度**，不一定是账户余额。密钥不限额时，余额显示「—」，卡片标「仅累计」。
- 建议这类站点每张卡片只放一个密钥。有的站返回的是整个账户的数字，多个密钥会重复相加。

想看今日、昨日、近 7 天和本月的用量，可以在设置里点这个 API 的「查看每日用量…」，另外填「系统访问令牌」和用户 ID（可选，不填一切照旧）。这时所有数字都是整个账户的，这个 API 要独占一张卡片；站点只给 Token 总数，输入、输出和缓存显示「—」。

New API 一类的站点还没在真实站点上验证过，遇到问题欢迎[提 issue](https://github.com/SS1XTEEN/flux/issues)。

## 隐私

- 密钥存在你 Mac 上一个只有你能读的文件里（未加密），只会发给你自己填写的中转站。
- 如果你填了「系统访问令牌」（见上文「查看每日用量」），它和密钥一样存放，也只会发给那个站。
- 没有账号，没有服务器，没有统计和遥测。
- 桌面小组件在沙盒里运行，没有联网权限，只读取 Flux 存在本机的结果。
- 在 Flux 里删除一个 API，它的密钥和数据会一起删掉。

所有数据都在 `~/Library/Application Support/Flux`，卸载时删掉这个文件夹和 Flux 就行。

## 从源码构建

```bash
git clone https://github.com/SS1XTEEN/flux.git
cd flux
python3 build.py --install
```

需要 Xcode Command Line Tools（`xcode-select --install`）。没有 Xcode 工程，也没有依赖要装，`build.py` 直接调用 `swiftc`，每次构建都会先跑测试。签名用系统自带的临时签名，不需要证书。

```text
src/app       菜单栏程序：同步、设置、对话框
src/widget    桌面小组件：读取本机数据并显示
src/shared    两边共用：数据目录、时段统计
tests         单元测试和端到端测试，不碰真实数据
```

想支持新的中转站，从 [`src/app/Direct+Parse.swift`](src/app/Direct+Parse.swift) 开始。

## 许可证

[MIT](LICENSE)
