# VoltHub

> **原生 macOS 全家桶电力、散热与电池健康遥测中枢**  
> Native Apple Silicon (M1–M4) Power, Thermal, Fan Control & Apple Ecosystem Battery Hub for macOS 26+ (Liquid Glass).

**VoltHub** 是一款专为 Apple Silicon Mac 打造的纯本地、零网络权限硬件电力与生态设备监测工具。直接基于 `IOKit`、`IOHIDEventSystemClient`、`AppleSMC` 与系统内置 `MobileDevice.framework` 实现毫秒级硬件遥测，采用 macOS 26+ 原生 **Liquid Glass（液态玻璃）** 界面规范构建。

---

## 核心特性

### 1. Mac 整机功耗、充电协议与电池电芯遥测
- **1 Hz 实时功率仪表盘**：精确读取整机总负载（`SMC PSTR`）、电源适配器输入（`SMC PDTR`）与电池充放电母线功率、电压、电流。
- **USB-PD 快充协议握手解析**：展示充电器额定功率、全部广播 PDO 电压/电流档位（`UsbHvcMenu`）、转换损耗以及 Mac 各 USB-C 接口对外下行供电功率。
- **充电历史自动记录**：自动积分每次充电会话的输入总能量（`Wh`）、充入电池能量（`Wh`）、峰值功率及完整充电功率曲线。

### 2. 全机硬件温度传感器与 Apple Silicon 风扇调速
- **40+ 颗硬件温度探针**：按芯片核心（`PMU tdie`）、电池组、主板电源管理、无线/存储分区展示全部实时摄氏度（`°C`）读数与趋势曲线。
- **Apple Silicon M1–M4 风扇转速控制**：支持 **系统自动**、**智能降温曲线** 与 **手动精确调速（RPM）** 三种策略（兼容 M3 / M4 系列 `Ftst` + `F*Md` + `F*Tg` 握手协议）；内置过热强制满速保护与进程退出自动恢复系统默认转速（Dead-man's switch）。

### 3. Apple 全家桶生态设备隔空监控（无需在手机 / 手表端安装任何 App）
- **iPhone / iPad（USB & Wi-Fi RemoteXPC 隔空遥测）**：
  - 处于同一局域网 Wi-Fi（已信任过此 Mac）或插线时，自动无线读取实时充放电瓦数（`W`）、电芯电压/电流、**电芯实时温度与生涯最高/最低温度**、等效内阻（`mΩ`）、循环次数、真实电池健康度（标称与 RawMax），以及手机端当前连接的充电头型号与 USB-PD 握手档位。
- **Apple Watch（无线桥接专属遥测）**：
  - 独立低延迟无线轮询通道，专属圆形电量仪表、磁吸无线充电座吸附感应、实时充电速率（`%/h`）与预计充满时间推算、实时电量趋势曲线及完整 SiP 芯片/固件规格识别。
- **AirPods 与妙控蓝牙配件**：
  - 支持读取 **AirPods 左耳（`L`）/ 右耳（`R`）/ 充电盒（`Case`）** 三仓独立电量、耳机与充电盒固件版本、三码序列号，以及妙控键盘 / 妙控鼠标 / 妙控板实时电量。

### 4. 顶部菜单栏多设备电量并排直显与极致低开销
- **菜单栏全家桶电量直显**：在 macOS 顶部菜单栏以原生 `isTemplate` 矢量图标并排展示 `Mac`、`iPhone / iPad`、`Apple Watch`、`AirPods 与蓝牙配件` 实时电量与充电闪电标识（支持自由勾选要显示的设备或切换为「功耗 + 设备电量 / 功耗 + 温度」模式）。
- 原生 AppKit `NSStatusItem` 等宽状态栏读数 + 液态玻璃快捷弹窗；关闭主窗口后自动停止一切后台 SwiftUI 视图刷新，仅保留极低开销的菜单栏与充电记录守护。
- **100% 本地运行**：不包含任何网络请求、统计上报或第三方依赖。

---

## 系统要求

- **硬件**：Apple Silicon Mac（M1 / M2 / M3 / M4 全系列）
- **系统**：**macOS 26.0** 及以上版本（原生启用 Liquid Glass 材质）
- **编译环境**（仅源码构建需要）：Swift 6.2+ / Xcode 26+

---

## 安装与使用

### 方式一：直接下载 `.dmg` 安装包
1. 从 [Releases](../../releases) 下载最新的 `VoltHub.dmg`，打开后将 **VoltHub.app** 拖入 `Applications`（应用程序）文件夹。
2. 由于开源版本使用本地 Ad-hoc 签名（未经过付费 Apple Developer ID 公证），首次打开若遇到系统提示「无法验证开发者」或「已损坏」，请在终端执行一次以下命令解除下载隔离属性即可正常打开：
   ```bash
   xattr -cr /Applications/VoltHub.app
   ```

### 方式二：从源码一键编译打包
```bash
git clone https://github.com/jdbscxz/VoltHub.git
cd VoltHub

# 编译 Release 版本并打包生成 VoltHub.app
./scripts/build-app.sh

# （可选）打包生成可分享的 VoltHub.dmg 安装镜像
./scripts/build-dmg.sh

# 启动应用
open VoltHub.app
```

---

## 目录结构

```text
VoltHub/
├── Package.swift
├── Sources/
│   ├── VoltHub/
│   │   ├── VoltHubApp.swift                 # 应用入口、单实例窗口与生命周期管理
│   │   ├── Core/
│   │   │   ├── PowerMonitor.swift           # 1Hz 采集调度与前后台零开销渲染门控
│   │   │   ├── FanControlManager.swift      # AppleSMC 风扇策略与安全提权 IPC
│   │   │   ├── Model/                       # PowerSnapshot / ChargeSession / 生态设备模型
│   │   │   └── Sensors/                     # IOKitBattery / HIDSensors / SMCReader / MobileDevice / Bluetooth
│   │   └── UI/                              # macOS 26 Liquid Glass 全中文界面与零抖动图表
│   └── VoltHubFanHelper/
│       └── main.swift                       # 按需启动的 AppleSMC 风扇写入助手（退出自动恢复自动模式）
└── scripts/
    ├── generate-icon.swift                  # CoreGraphics 矢量生成 10 尺寸 AppIcon.icns
    ├── build-app.sh                         # Release 编译、打包与签名脚本
    └── build-dmg.sh                         # DMG 安装镜像制作脚本
```

---

## 致谢与开源协议

- 灵感参考：[ResistanceTo/MiniWatts](https://github.com/ResistanceTo/MiniWatts)
- 开源协议：[MIT License](./LICENSE)
