<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/brand/butea-readme-banner-dark.png">
  <img alt="Butea Studio" src="docs/brand/butea-readme-banner-light.png" width="100%">
</picture>

# OpenPatchbay

OpenPatchbay 在 v0.6.0 及之前叫 Patchbay。驱动、命令行工具和它使用的文件夹仍叫 Patchbay，已有的设置不受影响。`install-app.sh` 会替换掉以前装在 `/Applications/Patchbay.app` 的旧应用。

macOS 虚拟音频接线工具，Butea Studio 出品：把硬件通道和单个 App 的声音组合成可命名的虚拟设备，供会议软件、录音软件当作麦克风使用。

[English](README.md)

## 先看这里

- **需要自己编译。** 没有签名公证过的安装包：你在自己的 Mac 上编译驱动和应用，用管理员密码安装驱动。
- **它会安装一个系统音频驱动。** 音频驱动出问题会影响全机的声音。两个脚本可以脱身：`sudo scripts/recover.sh` 重启音频服务，`sudo scripts/uninstall.sh` 移除驱动。
- **仅支持 macOS。** 不支持 Windows 和 Linux，也没有计划：驱动、引擎和应用都建立在 macOS 独有的框架上。
- **支持的版本**：按 macOS 14.4 或更新构建（进程音频捕获接口的要求），所以 macOS 14.4+（Sonoma）、15（Sequoia）、26（Tahoe）预期可用。实际只在 macOS 26、Apple 芯片、Xcode 27 上测试过；这个范围内的旧版本和 Intel Mac 都没试过。macOS 14.3 及更早无法运行。
- 依赖它之前请先看文末的"已知限制"。

## 功能

- 虚拟设备：运行时新建、改名、改通道数（1 到 16）、删除，不需要密码，不影响其他设备，重启后保留。
- 音源：任意硬件输入的任意通道；任意正在运行的 App 的声音，可选在捕获时不从扬声器出声。
- 连线：音源通道到设备通道任意映射，每条线单独增益。
- 监听：把到达虚拟设备的声音同时送到硬件输出。
- Pass-Thru：App 把虚拟设备选作输出，其他 App 从它的输入读到同样的声音，OpenPatchbay 没运行时也有效。
- 菜单栏应用加接线窗口，改动即时生效，没改动的连线不中断。
- 设备拔插、采样率变化、被捕获的 App 退出重开后自动恢复。
- 界面有英文、简体中文、繁体中文、日文，跟随系统语言（或系统设置里为这个 App 单独指定的语言）。日志文件始终是英文。要加一种语言：复制 `engine/Resources/en.lproj`，翻译等号右边的文字，再在 `engine/Info.plist` 里登记。

设计说明和各阶段计划在 [docs/development](docs/development)。

## 安装

需要 Xcode 命令行工具和 cmake。

```bash
scripts/signing-setup.sh
```

```bash
scripts/build.sh
```

```bash
sudo scripts/install.sh
```

```bash
scripts/install-app.sh
```

`signing-setup.sh` 可选但建议运行（不需要密码）：它在 `~/Library/Application Support/Patchbay/signing/` 建一个独立的钥匙串并加入钥匙串搜索列表，里面放一个自签名证书，之后 `build.sh` 用它给应用签名，重新编译后 macOS 不会再反复询问权限。`build.sh` 会在编译时下载 [libASPL](https://github.com/gavv/libASPL) v3.1.2。

安装会重启系统音频服务，全机声音中断一两秒。音频卡住时：`sudo scripts/recover.sh`。

彻底卸载：`sudo scripts/uninstall.sh`，删除 `/Applications/OpenPatchbay.app` 和 `~/Library/Application Support/Patchbay`，如果建过签名钥匙串，在"钥匙串访问"里移除 `patchbay-signing`。

## 配置

配置文件在 `~/Library/Application Support/Patchbay/config.json`，`patchbay example` 打印一份示例：

```json
{
  "devices": [
    {
      "uid": "local.patchbay.device.mic",
      "name": "My Mic",
      "channels": 2,
      "sources": [
        {
          "device": "USB Interface",
          "wires": [
            { "from": 1, "to": 1 },
            { "from": 1, "to": 2, "gainDB": -3 }
          ]
        },
        {
          "app": "com.apple.Music",
          "mute": false,
          "wires": [
            { "from": 1, "to": 1, "gainDB": -6 },
            { "from": 2, "to": 2, "gainDB": -6 }
          ]
        }
      ],
      "monitors": [
        {
          "device": "MacBook Pro Speakers",
          "wires": [
            { "from": 1, "to": 1 },
            { "from": 2, "to": 2 }
          ]
        }
      ]
    }
  ]
}
```

- 每个音源写 `device`（硬件输入）或 `app`（某个 App 的声音）之一。
- `device` 可以写设备的 UID、名字，或名字中唯一的一段。
- `app` 写 App 的 bundle identifier，`patchbay apps` 列出当前可用的。App 的辅助进程（如 `com.google.Chrome.helper`）会一并捕获。App 音源固定为 2 个通道。
- `mute` 为 true 时，被捕获的 App 不再从扬声器出声。
- 通道号从 1 开始；`gainDB` 省略时为 0。
- 一个虚拟设备可以有多个音源，声音相加。
- 虚拟设备的采样率跟随它第一个音源（支持 44100、48000、96000）；App 音源按系统默认输出设备的采样率算。
- 给设备写上 `sampleRate`（44100、48000 或 96000；界面里的“采样率”）就固定在这个采样率：设备不再跟随任何音源，音源改采样率时也不会被重建。接入它的硬件输入会被改成这个采样率；以其他采样率播放的 App 会在日志里报错并等待。
- `monitors` 把到达虚拟设备的全部声音同时送到硬件输出：`from` 是虚拟设备的通道，`to` 是硬件输出的通道。该硬件的采样率必须与虚拟设备相同，否则日志里会报错并等待。没有音源的虚拟设备，采样率跟随它的第一个监听设备。监听话筒时注意音箱的声学反馈。
- Pass-Thru：任何 App 把虚拟设备选作输出，其他 App 就能从它的输入读到同样的声音，并与配置的音源相加。这由驱动完成，引擎没有运行时也有效。
- 配置文件就是完整的设备清单：不在其中的虚拟设备会在启动时被移除。

## 运行

```bash
scripts/install-app.sh
```

这会把 `build/app.noindex/OpenPatchbay.app` 复制到"应用程序"文件夹并启动它，之后可以从 Mac 的 App 列表里打开；不需要密码，每次重新编译后再运行一次。只想临时运行可以直接 `open build/app.noindex/OpenPatchbay.app`。

应用没有 Dock 图标，常驻菜单栏；关掉窗口后接线继续工作，从菜单栏图标可以重新打开窗口、开关各个设备、设置登录时启动或退出。

窗口左侧是虚拟设备列表（每个有开关，下方 + / − 新建和删除），右侧是接线板：

- 三列：音源、虚拟设备、监听。音源和监听用各自标题旁的 + 添加。
- 从音源右侧的圆点拖到设备通道左侧的圆点，连一条线；从设备通道右侧的圆点拖到监听输出的圆点，把声音送去监听。
- 点一条线，在窗口底部调它的增益或删除它。
- 每个音源和监听卡片上有状态点（绿：运行中；橙：在等待，原因写在下面）和电平条。
- 改动立即生效并写入配置文件，不需要重启；没改动的连线不会中断。

第一次运行时 macOS 会询问麦克风和"录制系统音频"权限。没有运行过 `scripts/signing-setup.sh` 时，每次重新编译后会再问一次。弹窗没有回答之前，接线不会开始，系统里新开的音频流也会等待，所以看到弹窗请尽快回答。日志在 `~/Library/Logs/Patchbay/patchbay.log`。

音源拔掉、采样率变化、App 退出重开后都会自动恢复。

命令行工具 `engine/.build/release/patchbay`：`status`、`list`、`apps`、`add`、`remove`、`meter <设备>`、`selftest`、`run`（不开界面、在终端里前台按配置文件运行；不要和应用同时运行。这样运行时 App 音源可能拿不到权限而只读到静音）。

配置文件也可以手工编辑，应用启动时读取；应用运行期间以界面为准。`"enabled": false` 的设备不会被创建。

## 连线录音：使用中的经验

这些经验来自这样的接法：会议软件把 OpenPatchbay 的设备当话筒，录音软件直接录声卡（一轨录话筒输入，另一轨录声卡对电脑播放声的回送）。

- **录音软件用声卡，不要用虚拟设备。** 这样能录到全部输入，也不依赖 OpenPatchbay 是否在运行。
- **"对方听我没问题"不代表录音电平合适。** 会议软件会自动把偏小的话筒音量拉起来，录音软件录到的是话放的原始电平。看着录音软件的电平表调声卡上的话放：说话时峰值大多在 -18 dBFS 左右，最响处不超过 -6 dBFS。声卡的控制软件通常只改监听混音，不改录音电平。
- **动态大的嗓音在安全的峰值下平均值仍会偏低。** 差距在混音时补，不要继续加话放增益。
- **数字回送的音轨不需要留余量。** 它是应用播放内容的复制，录小一点没有好处，混音时拉低即可。里面顶到满刻度的采样点通常是应用送出来时就如此。
- **两个应用播进同一路回送会相加**，可能真的削波。把其中一个在它自己的播放器里调小，或者分开采集。
- **应用的输出音量滑块可能是灰的。** 输出设备是不支持电脑控制音量的声卡时就会这样，用声卡上的监听旋钮调。
- **删除一个虚拟设备后，之前选了它的应用可能无法启动音频**（录音软件可能提示找不到驱动，并且锁住设备菜单）。退出并重新打开那个应用，再选择设备。

## 已知限制

- 驱动的控制属性不检查调用方：以你的身份运行的任何进程都能增删 OpenPatchbay 的虚拟设备。
- 改名、改通道数，或音源改采样率，会以同一个 UID 重建设备，正在使用它的 App 可能需要重新选择。
- 改一条线或它的增益会重启那一个音源的路由，它的声音有短暂间断。
- 监听用的硬件必须与虚拟设备同采样率，没有重采样。
- 只支持 44.1、48、96 kHz；每个设备最多 16 通道，最多 32 个设备。
- 电平条只显示目的端的第一个通道。
- 尚未验证：有测量的长时间连续运行、在其他硬件上做监听、第三方 App 的 Pass-Thru。
- 没有效果器、录音功能，也没有公证过的安装包。

## 许可证

代码采用 [MIT](LICENSE) 许可。Butea Studio 名称和 oOps 图形（App 图标、菜单栏图标、`engine/Resources/favicon.png` 和 `docs/brand/`）不在该许可范围内；发布修改版时请替换。基于 [libASPL](https://github.com/gavv/libASPL)（MIT），编译时下载，不包含在本仓库中。
