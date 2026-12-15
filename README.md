# WorkBuddy 便携版 · 开源启动壳

把 WorkBuddy 装进 U 盘或任意非系统盘：换电脑不用重新登录、历史会话跟着盘走、还原卡重启不掉登录态。

> **本项目只包含「便携外壳」** —— 启动器、自愈脚本、目录约定、维护工具。
> **不包含 WorkBuddy 本体程序**（约 1.4 GB，著作权属于官方）。
> 使用前需在本机安装一次官方版本，然后由 `首次使用.cmd` 自动接入。

---

## 一、它解决什么问题

官方 WorkBuddy 默认装在 C 盘用户目录，配置与会话也落在 C 盘。这在三种场景下会难受：

| 场景 | 官方默认行为 | 后果 |
|---|---|---|
| 学校机房 / 网吧 / 还原卡 | 每次开机 C 盘回滚 | 每次都要重新登录，历史全丢 |
| 家里一台、公司一台、U 盘带走 | 每台机器算一台独立设备 | 手机端设备列表一堆重名机器，历史互相覆盖 |
| 装在 U 盘上用 | 启动时反复随机读移动盘 | 双击后几十秒没反应，以为卡死 |

本项目的做法是：**把「程序」「配置」「会话」「运行时」全部收进一个自包含目录**，用便携标记定位根目录（不认盘符），用目录联接把官方写死到 C 盘的两个路径接回本盘，再用启动器把这些动作压缩到 1 秒内完成。

---

## 二、与官方标准安装的区别

| 维度 | 官方标准安装 | 本项目便携版 |
|---|---|---|
| 程序位置 | `%LOCALAPPDATA%\Programs\WorkBuddy` | `<任意盘>\WorkBuddy\程序\` |
| 配置与会话 | `%USERPROFILE%\.workbuddy` | `<根>\.workbuddy\`，随盘走 |
| Chromium 数据 / 登录态 | `%LOCALAPPDATA%\CodeBuddyExtension` | 目录联接回 `<根>\localdata\` |
| 换一台电脑 | 视为新设备，需重新登录 | 插上即用，登录态与历史跟着盘 |
| 还原卡重启 | 登录态被抹掉 | 不受影响（写的是本盘） |
| 设备身份 | 取主机 `MachineGuid`，逐机不同 | 本盘自持随机 GUID，整块盘一台设备 |
| 设备显示名 | 主机名（多台重名分不清） | 可自定义，手机端能认出是哪块盘 |
| 安装方式 | 安装器 + 卸载项 + 注册表 | 解压即用，零注册表写入 |
| 与主机版共存 | 单实例锁冲突 | 按 `--user-data-dir` 隔离，可双开 |
| 升级 | 官方自动更新 | 官方链路在可移动盘失效，改「从本机搬运版本目录」（见第五节） |

### 核心优势

1. **零安装、零系统残留** —— 不写注册表、不写 C 盘配置目录，删掉目录即卸载干净。
2. **换机不断档** —— 登录态、会话、工作区、技能、记忆全在本盘；插到另一台机器，身份不变、历史可见。**前提：目标盘为 NTFS**（U 盘须先格式化，见第三节），因为登录态靠 NTFS 目录联接接回本盘。
3. **可与主机版同时开** —— 单实例锁按数据目录区分，本地监控端口 18488/18489/18490 自动回退。
4. **启动器自带自愈** —— 盘符漂移、目录联接被删、cookie 主密钥失效、旧盘符路径残留在数据库里，启动前自动修，不需要人工介入。
5. **完全可审计** —— 全部是 cmd / PowerShell / Python 明文脚本，没有二进制黑盒，任何人都能读懂每一行在做什么。

### 诚实的边界

- **冷启动仍受 U 盘物理限制**：启动器自身可以做到 1 秒，但主程序加载 `app.asar`（175 MB）需要顺序读，U 盘随机读约 24.7 MB/s，这一段是 10–60 秒，无法再压缩。装在本地磁盘（D 盘 / 移动固态）则接近官方速度。
- **依赖官方程序**：本仓库不含 `app.asar` 与 Electron 运行时。官方若改变版本目录结构，需相应调整启动器的版本选择逻辑（见 `docs\设计说明.txt` 第五节）。
- **升级需要一台装好官方版的机器**：官方更新服务在可移动介质上拒绝执行维护子命令（`--wb-stage-extract` 等直接 exit 2），便携版无法自升级。升级路径是「本机官方版 → 搬进本盘」，所以要么这块盘偶尔插回一台已更新的机器，要么接受版本滞后（见第五节）。
- **仅 Windows + NTFS**：启动器是 cmd + PowerShell；登录态随盘走依赖 NTFS 目录联接，
  目标盘必须是 NTFS（见第三节前提）。exFAT / FAT32 的 U 盘请先格式化，否则换机免登录失效。

---

## 三、快速开始

### 前提

- Windows 10 / 11（x64）
- **目标盘必须是 NTFS 文件系统**（U 盘出厂多为 exFAT / FAT32，须先格式化；见下方警告）
- 安装过一次官方 WorkBuddy（[www.workbuddy.cn](https://www.workbuddy.cn)）

> **先做这一步：把 U 盘格式化成 NTFS。** 本项目的「换机免登录」靠 NTFS 目录联接
> （`mklink /J`）把 `%LOCALAPPDATA%\CodeBuddyExtension` 接回本盘，登录态因此随盘走。
> **exFAT / FAT32 不支持目录联接**，联接建不起来，换机就得重新登录——整个方案的核心
> 直接失效；且这条联接没有「建不了就复制」的退路（不像 python / git）。
> **格式化会清空整块盘，先备份数据。** 以管理员身份打开 PowerShell 或 CMD，
> 把 `X:` 换成你的 U 盘盘符：
>
> ```
> format X: /FS:NTFS /Q
> ```
>
> 本机非系统盘（如 `D:`）通常已是 NTFS，可跳过。U 盘若已在用 NTFS，也先确认：
> `fsutil fsinfo volumeinfo X:` 看 File System Name 是否为 NTFS。

### 三步

```
1. 把本仓库解压/克隆到目标位置，例如 D:\WorkBuddy
   （U 盘请直接放在盘根：X:\WorkBuddy，且盘已按上方格式化为 NTFS）

2. 双击「首次使用.cmd」
   · 生成这块盘自己的设备身份（随机 GUID）
   · 建立运行时目录骨架
   · 探测本机已装的官方 WorkBuddy，自动复制进 程序\
   · 把程序自带的 python / PortableGit 接通（给维护工具用）
   · 创建根目录快捷方式 WorkBuddy.lnk

3. 以后双击 WorkBuddy.lnk 启动
```

首次接入程序时会把约 1.4 GB 复制进 `程序\`。实测（1.4 GB / 7475 个文件）：
本地机械硬盘约 **7 分钟**，固态约 **1–2 分钟**；U 盘按 3.5 MB/s 约 **7 分钟**。
小文件多，杀软实时扫描会显著拖慢这一步。只复制一次，之后每次启动都不再复制。

### 如果本机还没装官方版

`首次使用.cmd` 会提示去官网下载。装完后重新双击它即可。

### 如果程序已经在别的盘

不想重复下载安装，可以直接指定目录（程序会复制进来，源目录不受影响）：

```cmd
powershell -ExecutionPolicy Bypass -File bin\link-app.ps1 -Root "D:\WorkBuddy" -Source "E:\某处\WorkBuddy"
```

想省空间、接受「升级写回源目录」，加 `-Mode link` 改用目录联接。

---

## 四、目录结构

```
WorkBuddy\
├── 首次使用.cmd              ← 唯一入口，幂等，可反复跑
├── WorkBuddy.lnk             ← 首次使用后生成（含绝对路径，故不入库）
├── README.md
├── 启动器\
│   ├── 启动 WorkBuddy.cmd    启动主逻辑（环境、选版、看守）
│   ├── WorkBuddy启动.ps1     图形启动卡（自绘窗口）
│   └── workbuddy-mono-bw.ico
├── bin\                      自愈与维护脚本（PowerShell / Python）
│   ├── init-portable.ps1     身份与骨架初始化
│   ├── link-app.ps1          接入官方程序
│   ├── prepare-runtime.ps1   把 vendor 里的 python / git 接通
│   ├── boot-prep.ps1         启动前四合一准备（带两道闸门）
│   ├── repair-runtime.ps1    运行时自愈
│   ├── portable-local.ps1    目录联接维护
│   ├── portable-session.ps1  cookie 密钥重封装
│   ├── kill-portable.ps1     只清本盘实例
│   ├── prune-logs.py         日志回收
│   ├── verify-layout.py      布局校验（26 项）
│   ├── version-info.py       版本体检
│   ├── time-boot.py          启动耗时剖析
│   └── wbui.dll              DPI 感知助手（3 KB，可删，删了界面会变模糊）
├── tools\                    给人双击的维护入口
├── docs\                     设计说明 / 使用说明
├── 程序\                     ← 官方程序本体（不入库）
│   └── versions\<版本>\WorkBuddy-app.exe
├── .workbuddy\               ← 配置、会话、运行时（不入库）
│   ├── device-id             本盘设备身份（首次运行生成）
│   ├── portable.conf         设备名等可改项
│   └── binaries\             node / python / PortableGit / 连接器
├── data\                     临时、日志、备份（不入库）
├── logs\                     启动日志、自检报告（不入库）
├── workspace\                会话工作区（不入库）
├── AppData\                  Chromium 用户数据（不入库）
└── localdata\                被联接的产品数据根（不入库）
```

---

## 五、它是怎么做的

六个关键设计，详细推导见 [`docs\设计说明.txt`](docs/设计说明.txt)。

### 1. 盘符无关定位

盘符会漂移（家里 `E:`、机房 `F:`、本机 `D:`）。启动器不记盘符，靠 `.workbuddy\.wb-portable.marker` 上溯找根，最多三层。所有脚本都接受 `-Root` 参数，缺省时用同一套上溯逻辑。

程序根下的 `installRoot` 由主程序自己推导：`execPath` 上两级目录名是 `versions` → `installRoot = dirname(dirname(execPath))`。把程序收进 `程序\` 后，主程序那 8 处 `existsSync(join(installRoot, ...))` 自动跟着走，不需要改程序。

### 2. 设备身份自持

官方默认把 `.workbuddy\device-id` 改写成主机 `MachineGuid`。换机器 = 换设备 = 重新登录 + 历史不显示。

便携版用 `WORKBUDDY_DEVICE_ID` 与 `CLIENT_INFO_MACHINE_ID` 两个环境变量把身份钉死在本盘。**本仓库不写死任何常量** —— 每块盘首次运行时由 `init-portable.ps1` 生成一个随机 GUID 写入 `device-id` / `device-id.machine`，之后所有脚本读这个文件。

这样分发出去不会出现"所有人共用同一个设备 ID、在服务端互相覆盖"的问题。

### 3. 启动提速：45 秒 → 1 秒

原始实现里最贵的一步是 `copy /b app.asar`（175 MB 复制到 U 盘的 TEMP）。实测 **34 972 ms** —— 占全部启动耗时的八成，而且主程序本来就要顺序读一遍 `app.asar`，多复制一份既提不高命中率，还白等 35 秒。删掉即回到 1 秒级。

其余优化：四个独立 PowerShell 进程（每次冷启约 450 ms）合并成一个 `boot-prep.ps1`，并加两道闸门 —— 机器指纹未变就整段跳过自愈，目录联接已指向本盘就跳过重建。闸门命中时准备阶段 **约 100–200 ms**。

### 4. 数据目录联接

登录态的真实位置不是 cookie，也不是 Electron safeStorage/DPAPI，而是：

```
%LOCALAPPDATA%\CodeBuddyExtension\Data\Public\auth\workbuddy-desktop.info
```

这份密文用 `<根>\.workbuddy\keyblob` 里的静态密钥封装，与机器无关、可跨机通用 —— 但文件默认在 C 盘，还原卡一重启就没了。

便携版把 `%LOCALAPPDATA%\CodeBuddyExtension` 做成目录联接指向 `<根>\localdata\CodeBuddyExtension`，登录态随盘走。`boot-prep.ps1` 每次启动比对联接的 target，只在不对时才重建（一次 `Get-Item` 约 1 ms）。

### 5. 升级：官方链路在可移动盘上失效，改用「搬运」

先说结论：**官方自动更新在 U 盘上走不通，任何配置都救不回来**。这一节记录实测证据和替代方案。

**症状**：更新服务每小时检查一次（`204` = 已是最新，`200` 才下载）。有新版本时会下载约 554 MB 的包，然后调 launcher 解压 —— 失败、重试、删包，下次启动再来一遍。日志里循环出现：

```
State changed: downloading | progress=xx%
[ERROR] checkForUpdates error: terminated
```

**取证**：同一份 `WorkBuddy.exe`（md5 `a7f3166a…`，545,048 B），只换盘符：

| 盘符 | 介质类型 | 命令 | 结果 |
|---|---|---|---|
| C: / D: | FIXED | `--wb-activation-gc` | exit 0，正常输出 |
| E: | REMOVABLE | `--wb-activation-gc` | **exit 2，零输出** |
| E: | REMOVABLE | `--wb-stage-extract` | **exit 2，零输出** |

已排除的变量：纯 ASCII 路径同样失败（与中文路径无关）、管理员权限结果不变（与 UAC 无关）、USB 3.0/2.0 接口结果不变。而且进程 0.5 秒就返回、日志一行不写 —— 是入口处直接拒绝执行，不是解压到一半失败。

**为什么搬运可行**：启动器（`启动器\WorkBuddy启动.ps1`）不经过 launcher，直接 `start <版本目录>\WorkBuddy-app.exe`。launcher 只负责解压/切指针/GC 这些维护动作，启动时根本不参与。所以只要 `versions\<ver>\` 内容完整、`activation.record` 指对，就能起来。

**怎么做**：

1. 先在本机（C: / D:）把官方 WorkBuddy 升到目标版本。
2. 双击 `tools\便携版升级.cmd`。脚本自动扫描各盘的 WorkBuddy、按**数值**挑最高版、检查空间，然后 `robocopy` 增量搬运。
3. 等 10–25 分钟（U 盘小文件约 3–4 个/秒）。中途拔盘不会坏，重跑即从断点续传。
4. 退出便携版，双击根目录 `WorkBuddy.lnk`。起来后用 `tools\版本与升级.cmd` 确认版本。

只想看计划不动手：`bin\upgrade-from-local.ps1 -DryRun`。

**选版逻辑**（启动器侧，两处必须注意）：

- 优先读 `程序\activation.record` 第 4 行（主程序自己维护的「当前健康版本」），跟随它不会选错，也不会在用户手动降级后又自作聪明跑回新版。
- 该文件缺失时才枚举 `versions\*` 按「主.次.修订」**数值**取最大。**绝不能用 `dir /o-n`** —— 那是字符串降序，`10.0.0` 会排在 `9.9.9` 后面，到 10.x 就静默跑回旧版。

**两个副作用要注意**：

- `binaries\python\versions\*` 和 `PortableGit\versions\*` 是指向当前版本 `vendor\` 的目录联接。新版本启动时会自动重指，**确认重指完成前不要删旧版本目录**，否则 python/git 工具链立刻断。
- 旧版本由主程序启动时的 `VersionsGC` 自动回收（判据：非运行中、且不被运行时借用）。实测重启一次后旧目录即被清理，无需手工删。

升级一次约 **10–25 分钟**（1.2 GB / 7800 个文件），中途断掉不会损坏现有版本。

### 6. 启动卡 UI

自绘无边框窗口，600×360 逻辑坐标。三处坑：

- **150% DPI 缩放**：`powershell.exe` 未声明 dpiAware，系统会把整幅位图按 1.5 倍拉伸，字发虚且抖动。解法是加载 3 KB 的 `bin\wbui.dll` 调 `SetProcessDPIAware`，再用 `Graphics.ScaleTransform` 矢量放大到 900×540。
- **每帧全幅重绘**：渐变 + 柔光路径 + 抗锯齿圆角，单帧 23.8 ms，而定时器 33 ms → 帧率乱跳。改成静态层存位图（只在状态变化时重画）+ 每帧只做一次位图拷贝，降到 17.3 ms / 稳定 60 ms。
- **闪烁**：用 `Opacity` 做淡入会让窗口变成 layered window，与圆角 `Region` 在 DWM 里每帧重新合成。完全不用透明度，出现与消失都是干净的。

---

## 六、实测数据

同一台机器：2560×1600 @150% DPI，U 盘（NTFS）。

| 指标 | 优化前 | 优化后 |
|---|---|---|
| 双击到主程序开始启动 | ~45 秒 | **~1.0 秒** |
| 启动卡单帧绘制 | 23.8 ms | **17.3 ms** |
| 帧间隔 | 47 / 48 / 87 / 210 / 476 / 792 ms 乱跳 | **稳定 60–62 ms** |
| 准备阶段（闸门命中） | 4 次冷启 PowerShell，~9 秒 | **100–200 ms** |
| 准备阶段（全量自愈） | ~9 秒 | 1.9 秒 |

存储侧基准（U 盘 NTFS，用于推导上述结论）：

| 操作 | 实测 |
|---|---|
| 顺序冷读 | 24.7 MB/s |
| 连续写 | 3.5 MB/s |
| 写小文件 | 217 ms / 次（约 11.9 个/秒） |
| 同一文件追加写 20 次 | 4 849 ms |
| 同一文件一次写 20 行 | 6 ms |
| 文件改名 | ~160 ms |
| 删除 1 万个小文件 | 0.5–2 个/秒（41 分钟只清一半） |
| 复制 1.4 GB / 7475 文件到本地机械盘 | 439 秒（约 3.2 MB/s，杀软实时扫描会再拖慢） |

最后两行直接决定了两个实现决策：启动报告从 20 次追加写成 1 次；删除大目录改为「改名进 `_trash` 后由用户手动清」。

---

## 七、维护工具

| 入口 | 用途 |
|---|---|
| `tools\U盘自检.cmd` | 23 项体检，0 FAIL 才算健康 |
| `tools\一键维护.cmd` | 自检 → 清理 → 报告，一条命令跑完 |
| `tools\版本与升级.cmd` | 查看当前版本、可升级版本、升级状态 |
| `tools\便携版升级.cmd` | **从本机官方版搬运新版本**（U 盘上官方自动更新不可用，见第五节） |
| `tools\诊断.cmd` | 启动失败时收集日志 |
| `tools\修复-清理残留.cmd` | 锁文件 / ACL 卡死时用（需一次 UAC） |
| `tools\换机自检.cmd` | 换机器后确认身份、联接、运行时 |
| `tools\解除本机关联.cmd` | **清掉本机留下的两条联接**（盘拔走后必做，见 FAQ） |
| `tools\清理残留.cmd` | 清 `data\_trash` 与临时目录 |
| `tools\整理程序目录.cmd` | 把散在根目录的程序文件收进 `程序\` |
| `tools\启动方式切换.cmd` | 图形卡启动 ⇄ 纯命令行启动 |
| `tools\重启后自检.cmd` | 还原卡机房重启后确认状态还在 |
| `tools\卸载后收尾.cmd` | 删目录前清本机残留关联 |
| `tools\加入Defender排除.cmd` | 减少杀软对脚本的干扰 |
| `bin\verify-layout.py` | 26 项布局一致性校验 |
| `bin\lint-repo.py` | 仓库自检：编码、语法、私有信息、清单一致性 |
| `bin\time-boot.py` | 逐段测量启动耗时，定位新瓶颈 |

启动器参数：

```
--print      只打印环境变量与判定结果，不杀进程、不启动
--prepare    只做准备与预热，不启动
--no-kill    不动已有进程
--kill-all   连主机版一起清（排查单实例锁用）
--repair     强制全量自愈（忽略闸门）
```

---

## 八、常见问题

**Q：双击后提示「还没有 WorkBuddy 程序本体」**
说明 `程序\` 是空的。本仓库不含程序，先装官方版，再跑 `首次使用.cmd`。

**Q：首次启动很慢，正常吗？**
U 盘冷启动 10–60 秒属正常（`app.asar` 175 MB 顺序读）。第二次会快很多。装在本地磁盘不会有这个问题。

**Q：换机器后要重新登录？**
正常情况下不需要 —— 登录态在 `<根>\localdata\`，随盘走。若确实要求重登，先跑 `tools\换机自检.cmd` 看三项：`device-id` 是否与本盘一致、两条目录联接 target 是否指向本盘、`WORKBUDDY_DEVICE_ID` 是否已注入。

**Q：能和电脑上原有的 WorkBuddy 同时开吗？**
可以。进程清理只按可执行文件路径前缀匹配，主机版一律不动；单实例锁按 `--user-data-dir` 区分。

**Q：提示有新版本，下载完却装不上，过一会儿又重新下载？**
这是官方更新链路在可移动介质上的固有限制，不是配置问题 —— launcher 在 U 盘上直接拒绝执行 `--wb-stage-extract`（exit 2、零输出），下载的包解不开，重试三次后删除，下次启动再来一遍。正确做法是用 `tools\便携版升级.cmd` 从本机官方版搬运（见第五节）。已经下到盘上的包可以在 `.workbuddy\app\workbuddy-update-x64-workbuddy\` 下手工清掉，能回收约 554 MB。

**Q：升级后打不开了？**
`程序\activation.record` 第 4 行是当前健康版本，改回上一个版本目录名即可回退。用 `tools\版本与升级.cmd` 能看到有哪些版本可用。

**Q：想把盘转给别人 / 借别人电脑用过之后怎么办？**

`tools\解除本机关联.cmd`。它清掉的是**这台电脑上**的两条联接（`%LOCALAPPDATA%\CodeBuddyExtension`
和 `%USERPROFILE%\.workbuddy-key-fallback`）。不清的话，盘拔走后它们变成指向不存在盘符的悬空联接，
那台机器之后装官方 WorkBuddy 会把联接当成自己的数据目录，直接坏掉。

要连盘上的登录态一起清（真正「把盘交出去」），再加两步：删 `localdata\CodeBuddyExtension`、
删 `.workbuddy\device-id` 与 `device-id.machine`。这两步不可逆，先备份 `workspace\`。

**Q：界面文字发虚？**
`bin\wbui.dll` 被删了。重新运行一次启动卡会自动编译缓存（`Add-Type -OutputAssembly`）；也可直接把文件放回 `bin\`。

**Q：想改手机端显示的设备名？**
编辑 `.workbuddy\portable.conf` 里的 `device_name=`。多块盘建议各起一个名字。

---

## 九、授权与免责

- **本仓库代码**（启动器、脚本、文档）：MIT License，见 [LICENSE](LICENSE)。
- **WorkBuddy 本体程序**：著作权归官方所有，**不在本仓库内**，也不随本仓库分发。使用者需自行从官方渠道获取，并遵守其服务条款。
- 本项目是第三方封装的便携化方案，与官方无隶属关系。使用中出现的账号、数据、服务问题，请以官方说明为准。
- 便携化把登录态放在可移动介质上。说得直白一点：**这块盘本身就是一把钥匙** ——
  `.workbuddy\keyblob` 是静态密钥，登录密文与它同在盘上，**任何人捡到这块盘插上就能以你的身份登录，
  不需要你的密码**。盘会离开你身边时，请对它做整盘加密（BitLocker To Go / VeraCrypt 都行），
  并把解锁密码存在盘外。重要账号另开二次验证。

---

## 十、给贡献者

```
改脚本前先读 docs\设计说明.txt 的「编码纪律」一节。
cmd 与含中文的 ps1 必须存成 GBK + CRLF；
唯一会出事的组合是「UTF-8 无 BOM + 含中文」（PowerShell 5.1 按 GBK 读会吞行）。
docs\*.txt 与 *.md 是 UTF-8 + LF。
改完跑一次 bin\verify-layout.py，26 项全 OK 再提交。
```

欢迎提交：新的自愈场景、其他语言/发行版的适配、启动器 UI 改进。

提交前请确认没有把 `.workbuddy\`、`程序\`、`data\`、`logs\` 加进暂存区 —— `.gitignore` 已经排除了它们。
