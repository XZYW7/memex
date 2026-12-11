# Memex 局域网同步

让 Memex Dev 和电脑交换时间线卡片。电脑上的配对服务和 Notion 导入器可独立运行。Windows 可双击打包后的 `Memex-Sync.exe`。从源码运行需 Python 3.10 或更新版本、Tk 和本目录的依赖。

```sh
python -m pip install -r tools/peer_sync/requirements.txt
python tools/peer_sync/desktop_sync.py
```

1. 手机和电脑连到同一个 Wi-Fi。在电脑选择对应的 IPv4 地址，点击「开启连接」。如果 Windows 防火墙提示，请仅对自己的专用网络允许连接。
2. 在电脑显示二维码，用手机扫码复制配对文本。也可以用「复制配对链接」通过已配对设备的剪贴板传给手机。此链接包含访问密钥。
3. 在 Memex Dev 的「设置 → Wi-Fi 设备同步」粘贴配对文本。保存后可以点「立即同步」。应用启动和回到前台时也会尝试同步。Windows 上的 Memex 客户端通过同一个设置入口加入。同步期间保持电脑上的同步助手运行。
4. 在 Notion 将日记父页面导出为 Markdown & CSV 并包含子页面。解压到电脑后，在同步窗口选择「导入日记目录」。导入器识别标题或文件名中的日期，用日记正文生成 Memex 时间线卡片。再次导入会按 Notion 页面 ID 匹配，缺少 ID 的文件按相对路径匹配。

配对使用 AES-256-GCM 保护局域网交换。电脑上的卡片和密钥保存在当前用户的 MemexPeer 目录中。关闭连接后能离线导入。撤销配对后需要使用新链接重新配对。双方同时修改同一卡片时保留各自的内容并报告冲突。此版交换日记正文与卡片元数据，单卡上限 1 MiB，单次同步明文上限 8 MiB。附件文件、PKM 文件和聊天记录暂未接入交换协议。

Memex Dev 使用独立的 Android 包名和存储空间。需要带入 Google Play 版已有内容时，可以先在 Play 版创建官方备份，再在空白的 Memex Dev 里恢复一次。官方恢复会覆盖目标工作区，适合在 Dev 版建立工作区时操作。

[Notion 导出说明](https://www.notion.com/help/export-your-content)
