# Patchbay

macOS 虚拟音频接线工具：把硬件通道（以后还有单个 App 的声音）组合成可命名的虚拟设备，供会议软件、录音软件当作麦克风使用。

设计说明见 [docs/superpowers/specs/2026-11-29-patchbay-design.md](docs/superpowers/specs/2026-11-29-patchbay-design.md)。

## 现状

- 已有：驱动（可动态增删虚拟设备，重启后保留）、命令行引擎、配置文件驱动的多路通道接线与增益。
- 还没有：App 音源、监听输出、Pass-Thru、图形界面。接线目前靠命令行进程常驻运行。

## 安装

需要 Xcode 命令行工具和 cmake。

```bash
scripts/build.sh
sudo scripts/install.sh
```

安装会重启系统音频服务，全机声音中断一两秒。卸载：`sudo scripts/uninstall.sh`。

## 使用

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
        }
      ]
    }
  ]
}
```

- `device` 可以写设备的 UID、名字，或名字中唯一的一段。
- 通道号从 1 开始；`gainDB` 省略时为 0。
- 一个虚拟设备可以有多个音源，声音相加。
- 虚拟设备的采样率跟随它第一个已连接的音源（支持 44100、48000、96000）。
- 配置文件就是完整的设备清单：不在其中的虚拟设备会在 `run` 启动时被移除。

```bash
engine/.build/release/patchbay run
```

进程运行期间接线生效，Ctrl-C 停止。音源拔掉后会自动等待并在重新接上时恢复。

其他命令：`status`、`list`、`add`、`remove`、`meter <设备>`、`selftest`。
