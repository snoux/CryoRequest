"""只监听本机随机端口。每个测试独立计数，不输出请求头和文件内容。"""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit
from threading import Barrier, BrokenBarrierError, Lock
import json
import time

counts = {}
active = peak = 0
lock = Lock()
first_attempts = Barrier(2)


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        global active, peak
        path = urlsplit(self.path).path
        with lock:
            counts[path] = counts.get(path, 0) + 1
            number = counts[path]
            active += 1
            peak = max(peak, active)
        try:
            self.respond(path, number)
        except (BrokenPipeError, ConnectionResetError):
            pass
        finally:
            with lock:
                active -= 1

    do_POST = do_GET

    def respond(self, path, number):
        data = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        if path.startswith("/slow") or path in ["/score", "/fail", "/denied"]:
            time.sleep(0.15)
        status = 200
        content = "application/json"
        headers = {}
        if path == "/redirect":
            status = 302
            headers["Location"] = "http://localhost:%d/foreign" % self.server.server_port
        if path in ["/denied", "/foreign401"]:
            status = 401
        if path.startswith("/refresh") and self.headers.get("Authorization") != "Bearer new":
            status = 401
            if path in ("/refresh-users", "/refresh-orders"):
                # 两个服务都收到旧凭证后再响应，避免依赖客户端发送速度。
                try:
                    first_attempts.wait(timeout=4)
                except BrokenBarrierError:
                    status = 503
        if path == "/bad":
            status = 403
        if path == "/empty":
            status = 204
        boundary = self.headers.get("Content-Type", "").split("boundary=")[-1]
        value = {"number": number, "tenant": self.headers.get("Tenant", ""),
                 "authorized": self.headers.get("Authorization") is not None,
                 "app": self.headers.get("X-App", ""), "query": urlsplit(self.path).query,
                 "form": boundary and data.startswith(("--" + boundary).encode())
                         and b'name="title"' in data and b"avatar" in data
                         and b"file-only-secret" in data and b"from-disk" in data,
                 "user": {"id": 1, "name": "小明"}, "list": [{"id": 1, "name": "小明"}],
                 "user.name": "字面字段"}
        if path == "/inspect":
            value.update(body=data.decode(), content=self.headers.get("Content-Type", ""))
        if path == "/large":
            value["list"] *= 20000
        if path == "/echo" and self.command == "POST":
            value = json.loads(data)
        if path == "/stats":
            with lock:
                value = dict(counts, peak=peak)
        if path == "/null":
            value = None
        body = {"code": 77 if path == "/fail" else 200, "message": "服务提示", "data": value}
        if path == "/missing":
            body.pop("data")
        payload = json.dumps(body).encode() if status != 204 else b""
        if path == "/file":
            content = "application/octet-stream"
            payload = b"x" * 4194304
        self.send_response(status)
        self.send_header("Content-Type", content)
        self.send_header("Content-Length", str(len(payload)))
        for key, item in headers.items():
            self.send_header(key, item)
        self.end_headers()
        for i in range(0, len(payload), 65536):
            self.wfile.write(payload[i:i+65536])
            if path == "/file":
                time.sleep(0.004)


server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
print(server.server_port, flush=True)
server.serve_forever()
