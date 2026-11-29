# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise the local model interface without an installed model or a public network."""
import base64
import json
import subprocess
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Service(BaseHTTPRequestHandler):
    chats = 0
    redirected = False

    def log_message(self, *args):
        pass

    def reply(self, payload):
        data = json.dumps(payload).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path == "/api/tags":
            self.reply({"models": [{"name": name} for name in ["fixture-text", "fixture-vision", "remote-alias", "example:cloud", "redirect"]]})
        else:
            type(self).redirected = True
            self.send_error(404)

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        name = body["model"]
        if self.path == "/api/show":
            if name == "redirect":
                self.send_response(307)
                self.send_header("Location", f"http://127.0.0.1:{self.server.server_port}/trap")
                self.end_headers()
            else:
                data = {"capabilities": ["completion"] if name == "fixture-text" else ["completion", "vision"]}
                if name == "remote-alias":
                    data["remote_host"] = "example.invalid"
                self.reply(data)
        elif self.path == "/api/chat":
            assert name == "fixture-vision" and not body["stream"]
            msg, = body["messages"]
            assert set(msg) == {"role", "content", "images"} and "zh-Hant" in msg["content"]
            image, = msg["images"]
            assert base64.b64decode(image, validate=True).startswith(b"\xff\xd8")
            assert "sample.jpg" not in msg["content"] and "sample.mp4" not in msg["content"]
            type(self).chats += 1
            self.reply({"message": {"content": json.dumps({"tags": ["山", "山", " 圓形 ", ""]})}})
        else:
            type(self).redirected = True
            self.send_error(404)


if __name__ == "__main__":
    with ThreadingHTTPServer(("127.0.0.1", 0), Service) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            subprocess.run(["build/VisionChecks", "build/fixtures", str(server.server_port), "fixture-vision"], check=True, timeout=40)
            assert Service.chats == 2 and not Service.redirected
        finally:
            server.shutdown()
    print("PASS: loopback-only model selection, no forwarded redirects, no cloud or text-only models, photo and three-frame video labeling")
