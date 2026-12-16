"""Desktop pairing and Notion diary sync for Memex."""

import ipaddress
import os
from pathlib import Path
from queue import Empty, SimpleQueue
import socket
import sqlite3
import threading
import tkinter as tk
from tkinter import filedialog, messagebox, ttk

import qrcode

from notion_export import import_folder
from notion_online import NotionClient, NotionError, parse_page_id, sync_diary
from notion_preferences import NotionConnection, NotionPreferences
from peer import PeerStore, make_server


def lan_addresses():
    addresses = set()
    for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
        addr = ipaddress.IPv4Address(info[4][0])
        if addr.is_private and not addr.is_loopback and not addr.is_link_local:
            addresses.add(str(addr))
    return sorted(addresses)


def diary_result(counts):
    return (
        "新增 {added}，更新 {updated}，未变化 {unchanged}，双方已编辑 {conflicts}\n"
        "跳过 {skipped}，署名不匹配 {skipped_authorship}".format(**counts)
    )


class SyncWindow:
    def __init__(self, root, store):
        self.root, self.store, self.server = root, store, None
        root.title("Memex · 局域网同步")
        pane = ttk.Frame(root, padding=20)
        pane.pack(fill="both", expand=True)
        ttk.Label(pane, text="手机配对", font=("", 15, "bold")).pack(anchor="w")
        ttk.Label(pane, text="选择与手机同一 Wi-Fi 的电脑地址").pack(anchor="w", pady=(8, 4))
        options = lan_addresses()
        self.address = ttk.Combobox(pane, values=options, width=34)
        self.address.set(options[0] if options else "")
        self.address.pack(anchor="w")
        buttons = ttk.Frame(pane)
        buttons.pack(anchor="w", pady=8)
        self.toggle = ttk.Button(buttons, text="开启连接", command=self.toggle_server)
        self.toggle.pack(side="left")
        self.copy = ttk.Button(buttons, text="复制配对链接", state="disabled", command=self.copy_pair)
        self.copy.pack(side="left", padx=6)
        self.qr = ttk.Button(buttons, text="显示二维码", state="disabled", command=self.show_qr)
        self.qr.pack(side="left", padx=3)
        ttk.Button(buttons, text="撤销配对", command=self.revoke).pack(side="left")
        ttk.Label(pane, text="在 Memex Dev 的同步设置中粘贴链接。配对链接包含设备访问密钥。", wraplength=420).pack(anchor="w")
        ttk.Separator(pane).pack(fill="x", pady=14)
        ttk.Label(pane, text="Notion 日记", font=("", 15, "bold")).pack(anchor="w")
        self.preferences = NotionPreferences(store)
        self.connection = None
        self.notion_status = tk.StringVar()
        notion_buttons = ttk.Frame(pane)
        notion_buttons.pack(anchor="w", pady=(8, 4))
        self.notion_settings = ttk.Button(notion_buttons, text="设置 Notion 连接…",
                                          command=self.configure_notion)
        self.notion_settings.pack(side="left", padx=(0, 6))
        self.notion_pull = ttk.Button(notion_buttons, text="从 Notion 同步", command=self.pull_notion)
        self.notion_pull.pack(side="left")
        ttk.Label(pane, textvariable=self.notion_status, wraplength=420).pack(anchor="w", pady=(0, 8))
        try:
            self.connection = self.preferences.load()
            self.refresh_notion_status()
        except (OSError, ValueError, sqlite3.Error):
            self.notion_pull.configure(state="disabled")
            self.notion_status.set("无法读取已保存的 Notion 连接，请重新设置")

        ttk.Label(pane, text="从 Markdown 导入").pack(anchor="w", pady=(4, 5))
        self.author = tk.StringVar()
        fields = ttk.Frame(pane)
        fields.pack(anchor="w", pady=(0, 8))
        ttk.Label(fields, text="共享日记署名（个人日记留空）").pack(side="left", padx=(0, 8))
        ttk.Entry(fields, width=8, textvariable=self.author).pack(side="left")
        self.import_button = ttk.Button(pane, text="导入日记目录…", command=self.import_diary)
        self.import_button.pack(anchor="w")
        self.status = tk.StringVar(value="连接已关闭")
        ttk.Label(pane, textvariable=self.status, wraplength=420).pack(anchor="w", pady=(16, 4))
        root.protocol("WM_DELETE_WINDOW", self.close)

    def refresh_notion_status(self):
        self.notion_pull.configure(state="normal" if self.connection else "disabled")
        if self.connection:
            status = "连接已保存" if self.preferences.persistent else "连接仅在本次运行有效"
            self.notion_status.set(f"{status}，同步署名「{self.connection.author}」")
        else:
            self.notion_status.set("设置一次连接后可以直接读取 Notion")

    def configure_notion(self):
        dialog = tk.Toplevel(self.root)
        dialog.title("Notion 连接")
        dialog.transient(self.root)
        dialog.grab_set()
        frame = ttk.Frame(dialog, padding=18)
        frame.pack(fill="both", expand=True)
        frame.columnconfigure(1, weight=1)
        ttk.Label(
            frame,
            text="在 Notion 中创建有「读取内容」权限的内部集成，再把日记父页面连接到该集成。",
            wraplength=410,
        ).grid(row=0, column=0, columnspan=2, sticky="w", pady=(0, 10))

        existing = self.connection
        page_id = tk.StringVar(value=existing.page_id if existing else "")
        author = tk.StringVar(value=existing.author if existing else "七")
        token = tk.StringVar()
        fields = [
            ("父页面链接或 ID", page_id, None),
            ("日记署名", author, None),
            ("集成令牌", token, "*"),
        ]
        page_input = None
        for row, (label, value, mask) in enumerate(fields, start=1):
            ttk.Label(frame, text=label).grid(row=row, column=0, sticky="w", padx=(0, 8), pady=4)
            entry = ttk.Entry(frame, width=42, textvariable=value, show=mask)
            entry.grid(row=row, column=1, sticky="ew", pady=4)
            if row == 1:
                page_input = entry

        hint = "留空可保留当前令牌。" if existing else ""
        hint += (
            "令牌用当前 Windows 账户加密保存。"
            if self.preferences.persistent else "连接仅保存在本次运行期间。"
        )
        ttk.Label(frame, text=hint, wraplength=410).grid(
            row=4, column=0, columnspan=2, sticky="w", pady=(6, 10)
        )
        error = tk.StringVar()
        ttk.Label(frame, textvariable=error, wraplength=410).grid(
            row=5, column=0, columnspan=2, sticky="w"
        )

        def save():
            entered_token = token.get().strip() or (existing.token if existing else "")
            if not entered_token or not entered_token.isascii() or not entered_token.isprintable() or " " in entered_token:
                error.set("请输入有效的 Notion 集成令牌")
                return
            entered_author = author.get().strip()
            if entered_author not in ("七", "檬"):
                error.set("请输入日记标题里的署名")
                return
            try:
                normalized = parse_page_id(page_id.get().strip())
            except ValueError:
                error.set("请输入有效的 Notion 父页面链接或 ID")
                return
            connection = NotionConnection(normalized, entered_author, entered_token)
            try:
                self.preferences.save(connection)
            except (OSError, ValueError, sqlite3.Error):
                error.set("无法保护或保存 Notion 连接，请检查本机数据目录")
                return
            self.connection = connection
            self.refresh_notion_status()
            self.status.set("Notion 连接已设置")
            dialog.destroy()

        def clear():
            try:
                self.preferences.clear()
            except (OSError, sqlite3.Error):
                error.set("无法清除本机的 Notion 连接")
                return
            self.connection = None
            self.refresh_notion_status()
            self.status.set("Notion 连接已清除")
            dialog.destroy()

        actions = ttk.Frame(frame)
        actions.grid(row=6, column=0, columnspan=2, sticky="e", pady=(10, 0))
        ttk.Button(actions, text="清除连接", command=clear).pack(side="left", padx=(0, 6))
        ttk.Button(actions, text="取消", command=dialog.destroy).pack(side="left", padx=(0, 6))
        ttk.Button(actions, text="保存", command=save).pack(side="left")
        dialog.bind("<Escape>", lambda _: dialog.destroy())
        page_input.focus_set()

    def pull_notion(self):
        connection = self.connection
        if connection is None:
            return
        for button in (self.notion_pull, self.notion_settings, self.import_button):
            button.configure(state="disabled")
        self.notion_status.set("正在同步 Notion，首次读取可能需要一会儿…")
        results = SimpleQueue()

        def pull():
            try:
                client = NotionClient(connection.token)
                counts = sync_diary(self.store, client, connection.page_id, author=connection.author)
                results.put((counts, None))
            except NotionError as error:
                results.put((None, str(error)))
            except Exception:
                results.put((None, "同步中断，请重试"))

        def receive():
            try:
                counts, error = results.get_nowait()
            except Empty:
                self.root.after(100, receive)
                return
            for button in (self.notion_pull, self.notion_settings, self.import_button):
                button.configure(state="normal")
            if error:
                self.notion_status.set(error)
            else:
                self.notion_status.set(diary_result(counts))

        threading.Thread(target=pull, daemon=True).start()
        self.root.after(100, receive)

    def stop(self):
        if self.server:
            self.server.shutdown()
            self.server.server_close()
            self.server = None

    def toggle_server(self):
        if self.server:
            self.stop()
            self.copy.configure(state="disabled")
            self.qr.configure(state="disabled")
            self.address.configure(state="normal")
            self.toggle.configure(text="开启连接")
            self.status.set("连接已关闭")
            return
        try:
            addr = ipaddress.IPv4Address(self.address.get().strip())
            if not addr.is_private or addr.is_unspecified or addr.is_multicast:
                raise ValueError("请选择电脑的局域网 IPv4 地址")
            self.server = make_server((str(addr), 37641), self.store)
        except (ValueError, OSError) as error:
            self.status.set(str(error))
            return
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.copy.configure(state="normal")
        self.qr.configure(state="normal")
        self.address.configure(state="disabled")
        self.toggle.configure(text="关闭连接")
        self.status.set(f"正在监听 {addr}:37641")

    def pairing(self):
        host, port = self.server.server_address
        return self.store.pairing_uri(f"http://{host}:{port}")

    def copy_pair(self):
        self.root.clipboard_clear()
        self.root.clipboard_append(self.pairing())
        self.status.set("配对链接已复制")

    def show_qr(self):
        qr = qrcode.QRCode(border=4)
        qr.add_data(self.pairing())
        matrix = qr.get_matrix()
        scale = 5
        win = tk.Toplevel(self.root)
        win.title("手机配对")
        area = tk.Canvas(win, width=len(matrix)*scale, height=len(matrix)*scale,
                         bg="white", highlightthickness=0)
        area.pack(padx=12, pady=12)
        for y, row in enumerate(matrix):
            for x, dark in enumerate(row):
                if dark:
                    area.create_rectangle(x*scale, y*scale, (x+1)*scale, (y+1)*scale, fill="black", outline="")
        ttk.Label(win, text="用手机扫码复制文本，再粘贴到 Memex 的局域网同步设置。", wraplength=280).pack(padx=16, pady=(0, 12))

    def revoke(self):
        if messagebox.askyesno("撤销配对", "让所有现有配对链接失效？再次连接需要复制新链接。"):
            self.store.rotate_key()
            self.status.set("旧配对已撤销")

    def import_diary(self):
        directory = filedialog.askdirectory(title="选择 Notion 日记 Markdown 目录")
        if directory:
            try:
                counts = import_folder(self.store, directory, author=self.author.get().strip() or None)
                self.status.set(diary_result(counts))
            except (ValueError, OSError) as error:
                self.status.set(str(error))

    def close(self):
        self.stop()
        self.root.destroy()


if __name__ == "__main__":
    root = tk.Tk()
    directory = Path(os.environ.get("LOCALAPPDATA", Path.home() / ".local" / "share")) / "MemexPeer"
    SyncWindow(root, PeerStore(directory))
    root.mainloop()
