# Patchbay

macOS 虚拟音频接线工具：把硬件通道和单个 App 的声音组合成可命名的虚拟设备，供会议软件、录音软件当作麦克风使用。

设计说明见 [docs/superpowers/specs/2026-11-29-patchbay-design.md](docs/superpowers/specs/2026-11-29-patchbay-design.md)。

## 现状

- 已有：驱动（可动态增删虚拟设备，重启后保留）、配置文件驱动的多路接线与增益、硬件输入和单个 App 的声音两种音源、监听输出、Pass-Thru、带接线界面的菜单栏应用、登录时启动。
- 界面的鼠标操作（拖拽连线等）、菜单栏项和登录时启动还没有在真机上逐项验证过。

## 安装

需要 Xcode 命令行工具和 cmake。

```bash
scripts/build.sh
sudo scripts/install.sh
```

建议再运行一次 `scripts/signing-setup.sh`（不需要密码）：它在 `~/Library/Application Support/Patchbay/signing/` 建一个独立的钥匙串，里面放一个自签名证书，之后 `build.sh` 用它给应用签名，重新编译后 macOS 不会再反复询问权限。

安装会重启系统音频服务，全机声音中断一两秒。卸载：`sudo scripts/uninstall.sh`。音频卡住时：`sudo scripts/recover.sh`。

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
          "device": "SSL 12",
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
- `monitors` 把到达虚拟设备的全部声音同时送到硬件输出：`from` 是虚拟设备的通道，`to` 是硬件输出的通道。该硬件的采样率必须与虚拟设备相同，否则日志里会报错并等待。没有音源的虚拟设备，采样率跟随它的第一个监听设备。监听话筒时注意音箱的声学反馈。
- Pass-Thru：任何 App 把虚拟设备选作输出，其他 App 就能从它的输入读到同样的声音，并与配置的音源相加。这由驱动完成，引擎没有运行时也有效。
- 配置文件就是完整的设备清单：不在其中的虚拟设备会在启动时被移除。

## 运行

```bash
scripts/install-app.sh
```

这会把 `build/Patchbay.app` 复制到"应用程序"文件夹并启动它，之后可以从 Mac 的 App 列表里打开；不需要密码，每次重新编译后再运行一次。只想临时运行可以直接 `open build/Patchbay.app`。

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
