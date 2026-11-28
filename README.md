# selinux_hook KPM — 修改版构建

上游项目：[Admirepowered/selinux_hook](https://github.com/Admirepowered/selinux_hook)

本仓库提供**修正后的源码补丁 + 两个构建产物**（`normal` / `debug`），用于在
KernelSU / APatch / KernelPatch 上隐藏 SELinux 侧针对 Magisk / KSU 上下文的探测。

> 上游仓库没有 README、也没有 GitHub Releases（`module.json` 只给了一个 CDN 直链），
> 且其 1.1.7 源码里有两处实现会导致实际环境下过滤不生效 / 反被检测。本仓库即为修正版。

---

## 一、修了什么

### 1. 挂钩点错误 —— 导致 `/sys/fs/selinux/access` 完全没被过滤

上游在 `install_write_op_hooks()` 里优先 hook `sel_write_access()` / `sel_write_context()`。
但在部分厂商内核（实测小米 5.15）上，selinuxfs 的事务写入口是：

```
handle_sel_write_access(struct file *file, char *buf, size_t count)
handle_sel_write_context(...)
```

`sel_write_access()` 只会在某些内部路径（特权调用者）被调用，**app 的查询根本不经过它**。
结果就是模块“看起来加载成功、日志也在打”，但 app 侧的 access 查询全部直通内核，
真实 `avd.seqno` 原样泄漏。

用 kprobe 抓到的实际调用链（app uid 写 `/sys/fs/selinux/access` 时）：

```
khw:  (handle_sel_write_access+0x0/0x210) file=... buf=0xffffff88403e9008 count=0x2b
khwr: (selinux_transaction_write+0x7c/0xe8 <- handle_sel_write_access) ret=0x19
```

**修正**：优先解析并 hook `handle_sel_write_access` / `handle_sel_write_context`，
找不到才回落到原来的 `sel_write_*` 逻辑。

### 2. 伪造响应格式不对 —— 被判定为“内核级 SELinux 篡改”

上游对 DirtySepolicy 的固定探针直接返回硬编码字符串：

```
"0 0 0 0 1 0"
```

但内核 selinuxfs 实际格式是 `"%x %x %x %x %u %x"`，其中**第二个字段恒为 `ffffffff`**
（内核写死的常量）：

```
0 ffffffff 0 ffffffff 6 0     ← 内核真实输出（seqno=6）
0 0 0 0 1 0                   ← 上游伪造（第 2、4 字段是 0）
```

任何校验字段布局的检测，一眼就能看出这个响应不是内核给的，进而判定为
“内核侧在篡改 SELinux 读数”——在 APatch 系特征库中通常归类为
`folkPatch / APatch`（实测该检测项文档描述为空）。

**修正**：改为 `"0 ffffffff 0 ffffffff 1 0"`，字段布局与内核完全一致，只有 seqno 被降到干净值。

### 3. 附带修正：clean scope 不可用时的 seqno 兜底

`enter_clean_eval_scope()` 失败时（clean policy 快照未建立 / 槽位耗尽 / 4.9 路径），
上游会把 `data0` 清零，after-hook 直接返回，seqno 补丁被跳过。
修正为降级到 “只补 seqno” 模式，保证响应里不出现 live seqno。

### 4. 新增构建档位

| 档位 | 宏 | 行为 |
|---|---|---|
| normal（默认） | 无 | `pr_info` / `pr_warn` 编译为空，仅保留 `pr_err`，dmesg 零噪声 |
| debug | `make VERBOSE=1` | 保留每条请求的完整判定日志，便于现场排查 |

详细日志单次检测可产生数千行，本身是明显的内核 hook 指纹，**日常使用请用 normal 版**。

---

## 二、产物

| 文件 | 版本串 | 大小 | 用途 |
|---|---|---|---|
| `selinux_hook_1.1.7-normal.kpm` | `1.1.7` | 53,128 B | 日常使用，静默 |
| `selinux_hook_1.1.7-debug.kpm` | `1.1.7-debug` | 90,192 B | 排查问题，dmesg 详细 |

两者 `KPM_NAME` 均为 `selinux_magisk_access_filter`，**不能同时加载**。
两个文件见 [Releases](https://github.com/xzhaoran/selinux_hook-kpm/releases)。

---

## 三、安装 / 卸载

```bash
# 安装（KernelSU / SukiSU / APatch）
adb push selinux_hook_1.1.7-normal.kpm /data/local/tmp/
adb shell 'su -c "ksud kpm load /data/local/tmp/selinux_hook_1.1.7-normal.kpm"'
adb shell 'su -c "ksud kpm list"'

# 放到持久目录，重启后由管理器自动加载
adb shell 'su -c "cp /data/local/tmp/selinux_hook_1.1.7-normal.kpm /data/adb/kpm/selinux_magisk_access_filter.kpm"'

# 卸载
adb shell 'su -c "ksud kpm unload selinux_magisk_access_filter"'
```

APatch 管理器里也有 KPM 安装入口，选本地文件即可。

---

## 四、如何确认生效

`normal` 版几乎是静默的，只能靠行为验证。以 app uid（≥10000）对
`/sys/fs/selinux/access` 写入 `u:r:untrusted_app:s0 u:r:untrusted_app:s0 0`
后读回，期望得到：

```
0 ffffffff 0 ffffffff 1 0
```

而 root（uid 0，属设计内 bypass）看到的仍是真实的 `0 ffffffff 0 ffffffff N 0`（N 为真实 seqno）。

`debug` 版还可以在 dmesg 里看到：

```
[selinux_hook] hook handle_sel_write_access argc=3 mode=handle
[selinux_hook] DIRTYSEPOLICY clean avd seqno /sys/fs/selinux/access #1 uid=10291 ... ret=11
[selinux_hook] CLEAN /sys/fs/selinux/context #3 uid=10291 ... clean_ret=-22 query="u:r:magisk:s0"
```

---

## 五、自行编译

需要 `git`、`patch`、`make`，以及 Android NDK / Arm GNU Toolchain / apt 的
`gcc-aarch64-linux-gnu` 三者之一；KernelPatch 头文件树由脚本自动递归克隆。

```bash
./build.sh          # normal
./build.sh debug    # debug（VERBOSE=1）

# 指定官方工具链
TOOLCHAIN=$HOME/arm-gnu-toolchain-12.2.rel1-x86_64-aarch64-none-elf ./build.sh
```

脚本会克隆上游仓库、应用 `selinux_hook.patch`、覆盖 `Makefile`（新增 `VERBOSE=1` 开关）再编译。

---

## 六、实测环境

| 项 | 值 |
|---|---|
| 设备 | Xiaomi `vermeer`（23113RKC6C） |
| Android | 16（SDK 36） |
| 内核 | `5.15.194-android13-8-00019-gf4321180a397-ab15212794` |
| Root | SukiSU Ultra（KernelPatch KPM 运行时） |

在该环境下，SELinux 侧 `access seqno` 与 `folkPatch / APatch` 两项检测均通过。
对照实验：换成“加载 KPM 但不挂任何钩子”的空模块时，`folkPatch` 项消失、SELinux 项复现，
说明该项判定的是**拦截后的读数形态**，而不是 KPM 是否存在。

其他机型 / 内核未验证。

---

## 七、许可与声明

- 上游 `LICENSE` 为 **GPL-3.0**（注意 `module.json` 里写的是 `GPL-2.0-only`，两者不一致）。
  本仓库作为修改版，同样以 GPL-3.0 发布，完整文本见上游仓库的 `LICENSE`；
  修改点见 [`selinux_hook.patch`](selinux_hook.patch)。
- 内核模块在内核态执行任意代码，加载后果自负。请确认你有 boot.img / 恢复手段。
- 不保证能通过任何特定检测，也不对使用后果负责。
