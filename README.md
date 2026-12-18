# LMI-CarrierFix

修复 **Redmi K30 Pro（lmi / lmipro）HyperOS 移植版** 锁屏状态栏「双卡运营商名称被压成一根竖线」的 LSPosed 模块。

适用：`OS4.0.2.0.XJKCNXM`（Android 17）实测通过 · `OS3.0.306.2.WAFCNXM`（Android 16）静态核验通过

<p align="center">
  <img src="docs/before.png" width="46%" alt="修复前：只剩一根竖线">
  <img src="docs/fixed.png" width="46%" alt="修复后：中国联通 — Club | 小米移动">
</p>

左：修复前，左上角只剩一根竖线（宽度恰好等于分隔符 ` | ` 的 31px）。右：修复后正常显示「中国联通 — Club | 小米移动」。

## 现象

锁屏左上角的双卡运营商文本，两段名称都消失，只剩下中间那根分隔竖线；下拉控制中心里的同一组文本却显示正常。改状态栏密度、字号、主题、切换 5 个 SystemUI RRO 均无效。

## 根因

`MiuiSystemUI` 里的 `com.android.systemui.controlcenter.shade.MiuiCarrierTextLayout`：

```java
onMeasure(widthSpec, heightSpec):
    availableWidth = MeasureSpec.getSize(widthSpec)
    if (getQsHeaderLayout())          availableWidth /= 2
    if (getKeyguardHeaderLayout())    availableWidth = min(availableWidth, 200dip)   // = 550px @440dpi
    w = availableWidth - 分隔符宽度;  half = w / 2
    setCarrierMaxWidth(left,  half);  setCarrierMaxWidth(right, half)                // 异步下发
    super.onMeasure(makeMeasureSpec(availableWidth, keyguard ? AT_MOST : EXACTLY))
    setMeasuredDimension(keyguard ? getMeasuredWidth() : availableWidth, h)          // 自反馈

setCarrierMaxWidth(view, maxWidth):
    if (lastMaxWidth[slot] == maxWidth) return
    pendingTasks.remove(slot); handler.removeCallbacks(上一个任务)
    handler.postDelayed(task, 10ms)                                                  // 10ms 后才真正 setMaxWidth
```

两个设计凑在一起就成了死锁：

1. `setCarrierMaxWidth` 是 **延迟 10ms 异步执行** 的，而且每次新调用都会先把上一帧还没跑的任务 `removeCallbacks` 掉；
2. `onMeasure` 用自己的 `getMeasuredWidth()` 回填 measured 宽度，形成自反馈。

于是只要某一帧父容器把 `widthSpec` 收缩到 31px（正好是分隔符宽度），后续每帧算出的 `maxWidth` 就变成 0 或负数，新任务（负值 → 实际是空操作）不断取消掉上一帧那个「正确」的任务，宽度永久锁死在 31px。实测 `logcat -s MiuiCarrierTextLayout:D` 里同一毫秒内 `availableWidth=550 resultWidth=31` 与 `availableWidth=0 → 31` 交替出现，就是这个循环。

## 修复思路

不去改包重签（`MiuiSystemUI` 用小米官方签名 `CN=MIUI, O=Xiaomi`，私钥不可得），而是用 LSPosed 在运行时把这两个环节掰回来：

- 锁屏实例的 `onMeasure`：把 `widthSpec` 覆盖成 `AT_MOST(屏幕宽度)`，让 `onMeasure` 内部自己 clamp 到 `status_bar_keyguard_carrier_max_width`（200dp）。这样每帧算出的 `maxWidth` 恒等于 275px，异步任务不再被后续任务取消，死锁解除。
- `ControlCenterCarrierText.setMaxWidth(int)`：参数为负时直接 `setResult(null)` 吞掉，避免畸形的 `maxWidth` 落到子 View 上。

实测结果：`keyguard_carrier_layout` 从 31px → 489px，左「中国联通 — Club」302px + 分隔符 31px + 右「小米移动」156px，父容器 `keyguard_left_frame` 从 39px 撑到 497px。

## 跨版本兼容（v1.1）

v1.0 写死了 `keyguard_carrier_layout` 的资源 id `0x7f0b05e2`（OS4 的值）。OS3 上这个 id 变成了 `0x7f0b05fa`，写死 id 的版本会静默失效。v1.1 改成三级判定，任何一级命中即可：

1. **行为判定**：反射调用 `getKeyguardHeaderLayout()`，为 `true` 且 `getQsHeaderLayout()` 不为 `true`；
2. **资源名判定**：`getResources().getResourceEntryName(id) == "keyguard_carrier_layout"`（资源 id 每个 build 都会变，名字不变）；
3. **兜底**：旧硬编码 id。

另外：

- `findClassIfExists` 判空，ROM 里没有这个类时只打日志，不抛异常、不影响 SystemUI 启动；
- 父容器已经给出 `EXACTLY` 且宽度 ≥ 屏宽一半时直接放行，不动没有此 bug 的 ROM。

跨版本核验时，`MiuiCarrierTextLayout` / `onMeasure(II)` / `getKeyguardHeaderLayout()` / `getQsHeaderLayout()` / `ControlCenterCarrierText.setMaxWidth(I)` / `status_bar_keyguard_carrier_max_width = 200dip` 在 OS3 与 OS4 上逐条都能对上。

## 安装

前提：已 root，并装有 **LSPosed**（Zygisk Next / KernelSU 均可）。

1. 安装 `dist/LMI-CarrierFix-v1.1.apk`；
2. 打开 LSPosed 管理器 → 模块 → 启用「LMI锁屏运营商修复」；
3. 作用域勾选 **系统界面**（`com.android.systemui`）；
4. 重启手机（或 `su -c kill $(pidof com.android.systemui)`）。

验证：`logcat -s CarrierFix:V` 应看到

```
[CarrierFix] hook onMeasure OK
[CarrierFix] hook setMaxWidth OK
[CarrierFix] instance MiuiCarrierTextLayout id=0x7f0b05e2 keyguard=true
[CarrierFix] keyguard carrier widthSpec 934 -> AT_MOST(1080)
```

## 构建

需要：Windows PowerShell 5.1+、JDK（至少 `java.exe`，编译走 ecj 所以不需要 `javac`）、Android SDK `platforms/android-35/android.jar` 与 `build-tools`（aapt2 / zipalign / d8 / apksigner）、[ecj.jar](https://www.eclipse.org/downloads/download.php?file=/eclipse/downloads/drops4/R-4.6.3-201603071900/ecj-4.6.3.jar)。

```powershell
# 自动探测 SDK / JAVA_HOME / ecj.jar（放在仓库根目录）
.\build.ps1

# 或者全部手工指定
.\build.ps1 -AndroidJar D:\sdk\platforms\android-35\android.jar `
            -Aapt2 D:\sdk\build-tools\34.0.0\aapt2.exe `
            -D8 D:\sdk\build-tools\30.0.3\lib\d8.jar `
            -Apksigner D:\sdk\build-tools\28.0.3\lib\apksigner.jar `
            -Zipalign D:\sdk\build-tools\34.0.0\zipalign.exe `
            -Ecj .\ecj.jar -Keystore .\my.keystore
```

产物默认输出到 `dist/LMI锁屏运营商修复.apk`。

两个容易踩的坑，脚本里已经处理好：

- **Xposed API 桩类必须单独编译到 `stubout/`，只作 classpath，绝不能进 dex**。否则 LSPosed 会报 `The Xposed API classes are compiled into the module's APK` 并拒绝加载模块。
- 桩类的方法签名必须是 LSPosed 的真实签名（`findAndHookMethod` 返回 `XC_MethodHook.Unhook` 而不是 `void`），签名写错会在运行时抛 `NoSuchMethodError` 且完全无效果。

## 签名

`dist/` 里的 APK 用作者的测试证书签名（`CN=CarrierFix, O=LMI`，SHA-256 `A67E650A5D958E6D0993D0E8758D77ECBCC6AA18C855962A28C98F6EE2641FB0`），可以直接覆盖安装后续版本。仓库 **不包含** 私钥，自行构建请用自己的 keystore，签名不同无法覆盖安装，需先卸载旧版本。

## 兼容性

| 机型 / ROM | 状态 |
| --- | --- |
| lmi · OS4.0.2.0.XJKCNXM（Android 17） | 实测通过（489px） |
| lmi · OS3.0.306.2.WAFCNXM（Android 16） | 静态核验通过（行为/资源名判定命中） |
| 其他 MIUI / HyperOS 机型 | 未验证；同一类若存在，v1.1 的三级判定理论上可以兜住 |

## 目录

```
build.ps1                 # 一键构建（工具自动探测 + 参数覆盖）
module/
  AndroidManifest.xml     # 模块清单（xposedmodule / scope=com.android.systemui）
  assets/xposed_init      # 入口类
  src/                    # Hook.java
  stubs/                  # Xposed API 桩，仅供编译，不进 dex
  res/mipmap-*/           # 应用图标（48 / 72 / 96 / 144 / 192）
  artwork/                # 图标源文件与白底转透明脚本
dist/                     # 已签名 APK
docs/                     # 修复前后截图
```

## License

MIT
