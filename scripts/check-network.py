"""Real URLSession + fragmented SSE, no credentials, Internet, or UI."""
import http.server
import json
import os
import pathlib
import subprocess
import threading

ROOT = pathlib.Path(__file__).resolve().parents[1]
binary = ROOT/".build/debug/Checks"
observed=[]

class Endpoint(http.server.BaseHTTPRequestHandler):
    def log_message(self,*args):
        pass
    def do_POST(self):
        data=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        body=json.loads(data["messages"][1]["content"])
        request=body.get("request","branches")
        if request=="branches":
            assert len(body["groups"])==2
            assert "request" not in body and "variants" not in body
            assert data["max_tokens"]==16
        assert self.path=="/v1/chat/completions"
        assert self.headers["Authorization"]=="Bearer dummy-only"
        assert data["model"]=="test"
        observed.append(request)
        if request=="redirect":
            self.send_response(307)
            self.send_header("Location","/forbidden")
            self.end_headers()
            return
        if request=="retry" and 'thinking' in data:
            self.send_response(422)
            self.end_headers()
            return
        self.send_response(200)
        self.send_header("Content-Type","text/event-stream")
        self.end_headers()
        chunks=[b': ping\n\n',b'data: {"choices":[{"delta":{"reasoning_content":"C 1"}}]}\n\n',
                b'data: {"choices":[{"delta":{"content":"C 1"}}]}\n\n']
        if request=="branches":
            chunks=[b'data: {"choices":[{"delta":{"content":"1"}}]}\n\n',
                    b'data: {"choices":[{"delta":{"content":"2 "}}]}\n\n',
                    b'data: {"choices":[{"delta":{"content":"1"}}]}\n\n',
                    b'data: [DONE]\n\n']
        elif request=="unexpected":
            chunks=[b'data: {"choices":[{"delta":{"content":"S 600\\n"}}]}\n\n']
        elif request!="truncated":
            chunks.append(b'data: {"choices":[{"delta":{"content":"2\\nC 7"}}]}\n\n')
        for part in chunks:
            self.wfile.write(part[:11])
            self.wfile.flush()
            self.wfile.write(part[11:])
            self.wfile.flush()

with http.server.ThreadingHTTPServer(('127.0.0.1',0),Endpoint) as server:
    threading.Thread(target=server.serve_forever,daemon=True).start()
    env=dict(os.environ,EMV_FIXTURE_PORT=str(server.server_port))
    subprocess.run([binary],env=env,check=True,timeout=15)
    server.shutdown()
assert observed==["normal","retry","retry","truncated","redirect","unexpected","branches"],observed
print("PASS network: streaming, 422 compatibility, truncated response and redirect")
