# Memex 局域网同步

## 直接读写 Notion 日记

在新版 Android Dev 和 Windows 客户端中，分别进入「设置 → Notion 日记」。给同一个 [Notion 内部连接](https://developers.notion.com/guides/connections-and-tokens/internal-connections) 授予日记父页面的读取权限，在每台设备上填一次密钥和父页面链接。个人日记可无署名，共享日记只收录标题明确署名「七」的日期页。标题含「檬」的页会跳过。目录支持按年、月分层的子页面。

客户端直接访问 Notion，在打开、返回前台和提问时检查更新。本机加密缓存独立于时间线。普通聊天或快速问答按日期和关键词查找，最多把 6 篇匹配的片段和出处送给当前模型。断开连接会清除本机密钥和日记缓存，保留已导入卡片和聊天记录。无需运行下方同步助手。

要从 Memex 写入，请在原连接的 [内容权限](https://developers.notion.com/reference/capabilities) 中同时启用 Read content 和 Insert content。在时间线右上角点「写日记」，选择日期，输入文字后点「保存到 Notion」。个人日记默认使用父页下的 `YYYY-MM-DD` 子页，同日追加到末尾。共享日记需要另选「鹅卵石 · 七」并确认，使用已有的月份目录和署名「七」的日期页，新页面命名为 `YYYYMMDD-七`。若多页匹配或共享位置无法确定，会停止写入并保留草稿。

每个本机账号保留一份加密草稿，断开连接不会清除，删除本机账号会清除。草稿不会自动上传。写入结果未知时先到 Notion 核实，避免重复追加。尽量避免两台设备同时首次创建同一天的页面。

## 交换时间线卡片

让 Memex Dev 和电脑交换时间线卡片。电脑上的配对服务和 Notion 导入器可独立运行。Windows 可双击打包后的 `Memex-Sync.exe`。从源码运行需 Python 3.10 或更新版本、Tk 和本目录的依赖。

```sh
python -m pip install -r tools/peer_sync/requirements.txt
python tools/peer_sync/desktop_sync.py
```

1. 手机和电脑连到同一个 Wi-Fi。在电脑选择对应的 IPv4 地址，点击「开启连接」。如果 Windows 防火墙提示，请仅对自己的专用网络允许连接。
2. 在电脑显示二维码，用手机扫码复制配对文本。也可以用「复制配对链接」通过已配对设备的剪贴板传给手机。此链接包含访问密钥。
3. 在 Memex Dev 的「设置 → Wi-Fi 设备同步」粘贴配对文本。保存后可以点「立即同步」。应用启动和回到前台时也会尝试同步。Windows 上的 Memex 客户端通过同一个设置入口加入。同步期间保持电脑上的同步助手运行。

## 从 Notion 同步共享日记

1. 创建一个 **Internal connection**，权限只启用 **Read content**。在日记父页面右上角打开「⋯」，用「添加连接」把这个页面授权给新建的连接。 [Notion 开发者门户](https://app.notion.com/developers/connections) · [授权文档](https://developers.notion.com/guides/authorization/overview#internal-connection-auth-flow-set-up)
2. 在同步助手点「设置 Notion 连接…」，填写父页面链接、自己的署名和集成令牌，保存。Windows 用当前账户加密保存令牌。
3. 点「从 Notion 同步」。助手在指定父页面及其月份子页面查找署名匹配的日记，按 Notion 页面 ID 匹配已有卡片。以后可用同一个按钮拉取更新。已配对的手机和 Windows 客户端通过 Wi-Fi 同步收到卡片。

Notion 会把父页面的读取权限继承给子页面。助手先检查标题里的署名，再请求相符的页面正文。卡片在 Memex 里有本地编辑时，助手保留本地编辑并报告冲突。 [Notion 内部连接权限](https://developers.notion.com/guides/connections-and-tokens/internal-connections#how-permissions-work)

## 从 Markdown 导入

在 Notion 将日记父页面导出为 Markdown & CSV 并包含子页面。解压到电脑后，在同步窗口选择「导入日记目录」。导入器识别标题或文件名中的日期，用日记正文生成 Memex 时间线卡片。再次导入会按 Notion 页面 ID 匹配，缺少 ID 的文件按相对路径匹配。

按月分组的共享日记也可以选父目录。在「共享日记署名」填入自己的署名，例如 `七`。导入器识别 `20261210-七`、`20261207–七` 及其他普通日期格式。采用署名筛选时，只导入明确匹配的日记，月份索引和归属不清的页面会跳过。导入无署名的个人日记时，把署名留空。

配对使用 AES-256-GCM 保护局域网交换。电脑上的卡片和密钥保存在当前用户的 MemexPeer 目录中。关闭连接后能离线导入。撤销配对后需要使用新链接重新配对。双方同时修改同一卡片时保留各自的内容并报告冲突。此版交换日记正文与卡片元数据，单卡上限 1 MiB，单次同步明文上限 8 MiB。附件文件、PKM 文件和聊天记录暂未接入交换协议。

Memex Dev 使用独立的 Android 包名和存储空间。需要带入 Google Play 版已有内容时，可以先在 Play 版创建官方备份，再在空白的 Memex Dev 里恢复一次。官方恢复会覆盖目标工作区，适合在 Dev 版建立工作区时操作。

[Notion 导出说明](https://www.notion.com/help/export-your-content)
