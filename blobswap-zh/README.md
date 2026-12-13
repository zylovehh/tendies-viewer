**blobswap 汉化修复版**<br>
iOS 17.0–27.3 交互壁纸安装器，基于 [rooootdev/blobswap](https://github.com/rooootdev/blobswap)（GPL-3.0）。

**改了什么**

- 修复载体文件夹选不上：原版从弹窗里拉起 SwiftUI 文件选择器，部分系统上点「打开」没反应。本版改成主界面和设置里直接放「选择载体文件夹」按钮，走系统选择器（UIDocumentPickerViewController，asCopy=false），选完日志里会打印结果，保存失败也会弹窗说明。
- 界面简体中文：主界面、设置、壁纸页、在线壁纸库、文件浏览、日志全部汉化。
- 版本 1.0.1（build 2），显示名「blobswap 汉化版」，包名与原版相同，覆盖安装。

**怎么用**

1. 下载 Release 里的未签名 IPA，自己签名安装（签名要带 Siri 权限）。
2. 打开 App，点「选择载体文件夹」，在「我的 iPhone」下面随便进一个文件夹，点右上角「打开」。
3. 令牌获取成功后，「壁纸（PosterBoard）」就能点了，导入 .tendies 应用即可。

**编包说明**

源码暂放在 tendies-viewer 仓库的 blobswap-zh 分支下（blobswap-zh/ 目录），推该分支自动用 GitHub Actions 编未签名 IPA 并发 Release（标签 blobswap-zh-<提交号>）。图标 png 在仓库里以 base64 文本存放（`icon-asset.png.b64`），编包时由工作流解码还原到 `blobswap/other/blobswap.icon/Assets/`。

**鸣谢**<br>
[roooot](https://github.com/rooootdev) - 原版作者<br>
[lost](https://github.com/lostfnm) - hotd0g<br>
[jailbreak.party](https://github.com/jailbreakdotparty) - PartyUI<br>
[SerStars](https://github.com/SerStars) - 壁纸仓库<br>

本仓库遵循 GPL-3.0，见 LICENSE。
