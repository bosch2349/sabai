"""Local mock of OpenAI-compatible and Anthropic streaming endpoints, for end-to-end tests without network.
Run: python3 -I Tests/mock/mock_llm.py 8765   (records last request body to /tmp-free stdout)"""
import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer

class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def sse(self, events):
        self.send_response(200); self.send_header("Content-Type", "text/event-stream"); self.end_headers()
        for e in events: self.wfile.write(("data: " + e + "\n\n").encode()); self.wfile.flush()
    def do_GET(self):
        if self.path.endswith("/models"):
            body = json.dumps({"data": [{"id": "mock-b"}, {"id": "mock-a"}]}).encode()
            self.send_response(200); self.end_headers(); self.wfile.write(body)
    def do_POST(self):
        req = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        sys.stderr.write("REQ " + self.path + " " + json.dumps({"model": req.get("model"), "n": len(req.get("messages", [])), "system": "system" in req}) + "\n")
        if req.get("model") == "rate-limited":
            self.send_response(429); self.send_header("retry-after", "7"); self.end_headers(); self.wfile.write(b'{"error":"slow down"}'); return
        if self.path.endswith("/messages"):
            self.sse([json.dumps({"type": "message_start", "message": {"usage": {"input_tokens": 11}}}),
                      json.dumps({"type": "content_block_delta", "delta": {"type": "text_delta", "text": "안녕하세요, "}}),
                      json.dumps({"type": "content_block_delta", "delta": {"type": "text_delta", "text": "Anthropic 형식입니다."}}),
                      json.dumps({"type": "message_delta", "usage": {"output_tokens": 5}}),
                      json.dumps({"type": "message_stop"})])
        elif req.get("model") == "with-action":
            reply = "초안을 입력할게요.\n```action\n{\"type\":\"type_text\",\"text\":\"안녕하세요, 검토 후 회신드리겠습니다.\"}\n```"
            self.sse([json.dumps({"choices": [{"delta": {"content": reply}}]}), "[DONE]"])
        else:
            self.sse([json.dumps({"choices": [{"delta": {"content": "안녕하세요, "}}]}),
                      json.dumps({"choices": [{"delta": {"content": "OpenAI 호환 형식입니다."}}]}),
                      json.dumps({"choices": [], "usage": {"prompt_tokens": 9, "completion_tokens": 4}}),
                      "[DONE]"])

HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
