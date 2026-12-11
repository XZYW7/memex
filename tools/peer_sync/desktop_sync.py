"""Desktop pairing and Notion export import for Memex."""

import ipaddress
import os
from pathlib import Path
import socket
import threading
import tkinter as tk
from tkinter import filedialog, messagebox, ttk

import qrcode

from notion_export import import_folder
from peer import PeerStore, make_server


def lan_addresses():
    addresses = set()
    for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
        addr = ipaddress.IPv4Address(info[4][0])
        if addr.is_private and not addr.is_loopback and not addr.is_link_local:
            addresses.add(str(addr))
    return sorted(addresses)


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
        ttk.Label(pane, text="选择已解压的 Markdown 导出目录。按日期识别日记，重复导入会保留同步后的编辑。", wraplength=420).pack(anchor="w", pady=5)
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
                self.status.set(
                    "新增 {added}，更新 {updated}，未变化 {unchanged}，双方已编辑 {conflicts}\n"
                    "跳过 {skipped}，署名不匹配 {skipped_authorship}".format(**counts)
                )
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
