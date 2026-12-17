"""A loopback-only FastAPI-compatible speech fixture for the simulator smoke."""
import io
import json
import struct
import sys
import wave
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from socketserver import TCPServer


class SpeechFixture(BaseHTTPRequestHandler):
    def send(self, value, content_type="application/json"):
        body = json.dumps(value).encode() if content_type == "application/json" else value
        self.send_response(200)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == "/health":
            self.send({"backend": "fixture", "ui_management": False})
        elif self.path == "/v1/models":
            self.send({"data": [{"id": "fixture/voice", "task": "tts", "mode": "offline"}]})
        else:
            self.send_error(404)

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        if self.path == "/api/speech/model":
            self.send({"repo": "fixture/voice", "device": "fixture", "voices": ["default"]})
        elif self.path == "/api/speech/tts" and body.get("text") == "A remote test sentence.":
            buffer = io.BytesIO()
            with wave.open(buffer, "wb") as audio:
                audio.setparams((1, 2, 24000, 0, "NONE", "not compressed"))
                audio.writeframes(struct.pack("<2h", 25, -25) * 12000)
            self.send(buffer.getvalue(), "audio/wav")
        else:
            self.send_error(400)


class LoopbackServer(ThreadingHTTPServer):
    def server_bind(self):
        # Avoid reverse DNS in HTTPServer.server_bind. This fixture is local only.
        TCPServer.server_bind(self)
        self.server_name = "localhost"
        self.server_port = self.server_address[1]


with LoopbackServer(("127.0.0.1", 0), SpeechFixture) as server:
    Path(sys.argv[1]).write_text(str(server.server_port))
    server.serve_forever()
