# 壁纸查看器

导入装满 .tendies 的 zip，每张壁纸都能点开看交互效果。

## 来源致谢

原生真机预览的舞台代码来自开源项目 **Camlo · 开幕**（GPLv3 协议，见根目录 `LICENSE`）：

- `TendiesViewer/CAPackageHost.h` / `CAPackageHost.m`：整文件搬自上游 `Camlo/Bridge/`，保留原文件头署名（错误域字符串改成本应用的）。
- `TendiesViewer/LiveCAPreviewView.swift`：搬自上游 `Camlo/Views/Vault/LiveCAPreviewView.swift` 的画布判定与舞台部分，必要依赖类型搬自上游 `Camlo/Engine/CamloModels.swift` 与 `Camlo/Engine/PosterStyleGenerator.swift`，保留原署名与标识符。搬入时改了几处，文件内逐处注释：判定入口换成解压目录、状态名候选表修正、时钟显示真实日期时间并按分钟刷新、去掉语言管理器依赖、质检修复（KVC 白名单、横屏/iPad 整张适配、加载警告、逐画布对齐、跟手插值）。上游图库预览卡片界面未搬入。
- `TendiesViewer/MotionTiltManager.swift`：整文件搬自上游 `Camlo/Helpers/MotionTiltManager.swift`（陀螺仪倾斜视差），保留原文件头署名，未改逻辑。
- `LICENSE` 随 App 资源一起分发（工程 Resources 引用仓库根目录的 LICENSE）。

其余代码（网页壳、桥、加密包解密、zip 解压、缓存、全屏预览界面）为本项目自写。本仓库整体按 GPLv3 发布。
