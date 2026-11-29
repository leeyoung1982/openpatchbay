# Patchbay 阶段 1（固定设备 + 命令行引擎）Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 系统里出现一个名为 `58A Mono (Patchbay)` 的 2 通道虚拟设备，命令行引擎把 SSL 12 输入 1 实时送进它的两个通道，会议软件可选它当麦克风。

**Architecture:** C++17 驱动基于 libASPL，提供一个回环设备（写入输出的声音出现在输入）。Swift 命令行引擎建一个私有聚合设备（SSL 12 为主时钟，虚拟设备开漂移补偿），在一个 IOProc 里按混音矩阵把硬件输入写到虚拟设备输出。

**Tech Stack:** C++17、libASPL v3.1.2、CMake；Swift 6、SwiftPM、Core Audio HAL C API、XCTest。

**Spec:** `docs/superpowers/specs/2026-11-29-patchbay-design.md`

## Global Constraints

- macOS 26.7，arm64；ad-hoc 签名（`codesign -s -`）；不分发。
- 驱动 bundle 名 `Patchbay.driver`，标识 `local.patchbay.driver`，安装到 `/Library/Audio/Plug-Ins/HAL/`。
- 采样率 44100 / 48000 / 96000，默认 48000；通道数 1 到 16，阶段 1 固定为 2。
- 实时线程（驱动 IO 回调、引擎 IOProc）里不分配内存、不加锁、不打日志。
- 不改 SSL 360 设置，不动 Loopback 的 `ARK.driver` 和它的设备。
- 需要 sudo 的步骤只出现在 `scripts/install.sh` 和 `scripts/uninstall.sh`，由用户本人运行。
- 不使用 Loopback 的名字、界面、图标、代码。

## Review Focus

1. 没有任何程序往虚拟设备写声音时，读它的程序应得到静音，而不是缓冲区里循环的旧声音。→ Task 2 的 `ReadAfterWriterStops_ReturnsSilence`。
2. 配置里的音源通道号超过设备实际通道数时，引擎应报出明确错误并退出，而不是崩溃或越界读。→ Task 4 的 `testSourceChannelOutOfRangeThrows`。
3. SSL 12 在运行中被拔掉时，引擎应停止路由并打印原因，重新插上后自动恢复，而不是崩溃或挂死。→ Task 5 的手动验收步骤。
4. SSL 12 的采样率被 Logic 改成 44.1 或 96 kHz 时，会议软件听到的声音不应变调。→ Task 5 的手动验收步骤。
5. 腾讯会议和飞书同时把虚拟设备当麦克风时，两边都应有声音。→ Task 3 的 `selftest` 开两个读取端。

---

## 文件结构

| 文件 | 职责 |
|---|---|
| `driver/CMakeLists.txt` | 拉取并编译 libASPL，产出 `Patchbay.driver` bundle 和驱动单元测试 |
| `driver/Info.plist` | HAL 插件的 bundle 信息与工厂 UUID |
| `driver/src/RingBuffer.hpp` | 单写多读、按采样时间寻址的无锁环形缓冲区 |
| `driver/src/LoopbackDevice.hpp/.cpp` | 一个回环设备：输入流、输出流、IO 回调 |
| `driver/src/Driver.cpp` | 插件入口，创建插件对象并添加固定设备 |
| `driver/tests/RingBufferTest.cpp` | 环形缓冲区测试（不依赖框架，`assert` 加 `main`） |
| `engine/Package.swift` | SwiftPM 包：库 `PatchbayCore`，可执行 `patchbay` |
| `engine/Sources/PatchbayCore/MixMatrix.swift` | 纯函数混音矩阵 |
| `engine/Sources/PatchbayCore/AudioHardware.swift` | Core Audio 设备查询的薄封装 |
| `engine/Sources/PatchbayCore/Route.swift` | 聚合设备与 IOProc 的建立、运行、拆除 |
| `engine/Sources/patchbay/main.swift` | 命令行：`list`、`run`、`selftest` |
| `engine/Tests/PatchbayCoreTests/*.swift` | 单元测试 |
| `scripts/build.sh` `install.sh` `uninstall.sh` | 编译签名、安装、卸载 |

---

### Task 0: 验证自签名驱动能被 macOS 26 加载

**Files:** Create `scripts/spike-sinewave.sh`

- [ ] **Step 1:** 脚本把 libASPL v3.1.2 克隆到 `build/libASPL`，运行 `make examples CODESIGN_ID=-`。预期：产出 `SinewaveDevice.driver`。
- [ ] **Step 2:** 请用户运行 `sudo build/libASPL/examples/install.sh`。
- [ ] **Step 3:** 运行 `system_profiler SPAudioDataType | grep -i sine`。预期：出现该设备。未出现则查看 `log show --predicate 'process == "coreaudiod"' --last 2m` 找原因；确认无法加载则停下，回到设计讨论。
- [ ] **Step 4:** 请用户运行 `sudo build/libASPL/examples/install.sh -u` 卸载示例。提交脚本。

### Task 1: 仓库骨架与构建脚本

**Files:** Create `driver/CMakeLists.txt`、`driver/Info.plist`、`driver/src/Driver.cpp`（空插件，无设备）、`scripts/build.sh`、`scripts/install.sh`、`scripts/uninstall.sh`

**Interfaces:**
- Produces: `scripts/build.sh` 产出 `build/Patchbay.driver`（已 ad-hoc 签名）和 `build/driver-tests`；`install.sh` 复制到 HAL 目录并 `killall coreaudiod`；`uninstall.sh` 删除并重启。

- [ ] **Step 1:** CMake 用 `FetchContent` 取 libASPL `v3.1.2`；目标 `Patchbay` 为 `MODULE` 库，`BUNDLE` 属性开启，扩展名 `driver`。`Info.plist` 里 `AudioServerPlugIn` 工厂函数名 `PatchbayEntryPoint`。
- [ ] **Step 2:** 运行 `scripts/build.sh`。预期：`codesign -dv build/Patchbay.driver` 显示 `Signature=adhoc`。
- [ ] **Step 3:** 提交。

### Task 2: 环形缓冲区

**Files:** Create `driver/src/RingBuffer.hpp`，Test `driver/tests/RingBufferTest.cpp`

**Interfaces:**
- Produces:
  ```cpp
  class RingBuffer {
  public:
      RingBuffer(uint32_t channels, uint32_t capacityFrames);
      // 把 frames 帧交错 float32 写到采样时间 sampleTime 处；与已有内容相加（多个写入端混音）
      void Write(const float* interleaved, uint32_t frames, int64_t sampleTime) noexcept;
      // 读采样时间 sampleTime 处的 frames 帧；超出最近写入范围的部分填 0
      void Read(float* interleaved, uint32_t frames, int64_t sampleTime) noexcept;
  };
  ```

- [ ] **Step 1: 写失败测试**
  - `WriteThenRead_RoundTrips`：2 通道，写 480 帧递增值于 t=1000，读 t=1000 得到相同值。
  - `ReadWrapsAroundCapacity`：容量 1024，写 t=900 起 300 帧，读回一致。
  - `ReadBeforeAnyWrite_ReturnsSilence`：全 0。
  - `ReadAfterWriterStops_ReturnsSilence`：写 t=0 起 480 帧，读 t=48000 起 480 帧，全 0。
  - `TwoWritersSameTime_AreSummed`：两次各写 0.25 于同一时间，读得 0.5。
- [ ] **Step 2:** `scripts/build.sh && build/driver-tests`，预期编译失败。
- [ ] **Step 3:** 实现。读过的区域在读取后清零，这样“写入端停止后读到静音”和“多写入端相加”可以同时成立；多个读取端因此需要各自的读取不清零策略，采用“写入端在跨入新区域时先清零再写”来代替，具体由实现者保证五个测试同时通过。
- [ ] **Step 4:** 测试通过。提交。

### Task 3: 回环设备与自检

**Files:** Create `driver/src/LoopbackDevice.hpp/.cpp`，Modify `driver/src/Driver.cpp`，Create `engine/Package.swift`、`engine/Sources/PatchbayCore/AudioHardware.swift`、`engine/Sources/patchbay/main.swift`

**Interfaces:**
- Consumes: `RingBuffer`。
- Produces:
  - 驱动：设备名 `58A Mono (Patchbay)`，UID `local.patchbay.device.default`，2 进 2 出，float32，默认 48000。
  - `AudioHardware.swift`：
    ```swift
    public struct AudioDeviceInfo { public let id: AudioObjectID; public let uid: String; public let name: String; public let inputChannels: Int; public let outputChannels: Int; public let sampleRate: Double }
    public enum AudioHardware {
        public static func allDevices() throws -> [AudioDeviceInfo]
        public static func device(uid: String) throws -> AudioDeviceInfo?
        public static func device(nameContains: String) throws -> AudioDeviceInfo?
    }
    ```
  - 命令行：`patchbay list` 打印所有设备；`patchbay selftest` 向虚拟设备输出写 1 kHz 正弦 2 秒，同时用两个独立读取端从输入读，两端的 RMS 都在 0.3 到 0.8 之间则打印 `PASS` 并退出 0；停止写入后再读 0.5 秒，RMS 小于 0.001。

- [ ] **Step 1:** 实现驱动设备（libASPL 的 `Device`、`Stream`、`IORequestHandler`）。
- [ ] **Step 2:** 实现 `AudioHardware` 与 `list`、`selftest`。
- [ ] **Step 3:** 请用户运行 `scripts/install.sh`。运行 `swift run --package-path engine patchbay list`，预期出现 `58A Mono (Patchbay)`。
- [ ] **Step 4:** 运行 `patchbay selftest`，预期 `PASS`。提交。

### Task 4: 混音矩阵

**Files:** Create `engine/Sources/PatchbayCore/MixMatrix.swift`，Test `engine/Tests/PatchbayCoreTests/MixMatrixTests.swift`

**Interfaces:**
- Produces:
  ```swift
  public struct Wire: Codable, Equatable { public var sourceChannel: Int; public var destChannel: Int; public var gain: Float }
  public struct MixMatrix {
      public init(sourceChannels: Int, destChannels: Int, wires: [Wire]) throws   // 通道号越界抛 MixError.channelOutOfRange
      // 非交错缓冲区；先清零 dest，再按线相加。实时安全。
      public func process(source: [UnsafePointer<Float>], dest: [UnsafeMutablePointer<Float>], frames: Int)
  }
  ```
  通道号从 0 起。

- [ ] **Step 1: 写失败测试**：`testOneSourceToTwoDests`（源 0 接目标 0 和 1，增益 1，两路都等于源）；`testGainApplied`（增益 0.5）；`testTwoSourcesSummed`；`testUnwiredDestIsSilent`；`testSourceChannelOutOfRangeThrows`（16 路源，线的 `sourceChannel` 为 16）。
- [ ] **Step 2:** `swift test --package-path engine`，预期失败。
- [ ] **Step 3:** 实现。
- [ ] **Step 4:** 测试通过。提交。

### Task 5: 路由与 `run` 命令

**Files:** Create `engine/Sources/PatchbayCore/Route.swift`，Modify `engine/Sources/patchbay/main.swift`

**Interfaces:**
- Consumes: `AudioHardware`、`MixMatrix`、`Wire`。
- Produces:
  ```swift
  public final class Route {
      public init(sourceUID: String, destUID: String, wires: [Wire]) throws
      public func start() throws
      public func stop()
      public var onStopped: ((String) -> Void)?   // 设备消失等原因导致停止时回调
  }
  ```
  命令行：`patchbay run --source "SSL 12" --channel 1 --dest local.patchbay.device.default`，`--channel` 从 1 起，接到目标的全部通道。

- [ ] **Step 1:** 实现：建私有聚合设备（`kAudioAggregateDeviceIsPrivateKey`），主设备为音源，目标设备开漂移补偿；IOProc 里从聚合设备输入中取音源通道，经 `MixMatrix` 写到聚合设备输出中属于目标设备的通道，其余输出清零。监听设备列表变化，音源消失时停止并回调，`run` 命令每 2 秒重试一次。
- [ ] **Step 2:** 运行 `patchbay run …`，对话筒讲话，同时运行一个读取虚拟设备输入并打印峰值的检查（复用 `selftest` 的读取端，加 `patchbay meter --device <uid>`）。预期峰值随讲话变化。
- [ ] **Step 3: 手动验收**（用户）：腾讯会议麦克风选 `58A Mono (Patchbay)`，测试电平正常；运行 30 分钟无断续；拔插 SSL 12 后自动恢复；在 Logic 把采样率改到 44.1 kHz 后声音不变调。
- [ ] **Step 4:** 提交，打标签 `v0.1.0`。

---

## 后续阶段

阶段 2 到 5 各自在开始时写独立的计划文件，放在同一目录。
