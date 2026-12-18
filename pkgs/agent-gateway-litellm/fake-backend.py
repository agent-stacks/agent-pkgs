"""A model gateway that speaks only OpenAI chat completions, as the
backend the contract test routes LiteLLM to: it lists the models it is
started with, and answers every request with the model it was asked
for, so the test sees which backend model an alias reached.

  python3 fake-backend.py <port> <model id>...

Standard library only.
"""

import http.server
import json
import sys
import time

PORT = int(sys.argv[1])
MODELS = sys.argv[2:]


class Handler(http.server.BaseHTTPRequestHandler):
    def reply(self, code, body):
        data = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path == "/v1/models":
            self.reply(200, {"object": "list", "data": [{"id": m, "object": "model"} for m in MODELS]})
        else:
            self.reply(404, {"error": "not found"})

    def do_POST(self):
        if self.path != "/v1/chat/completions":
            self.reply(404, {"error": f"{self.path} is not served here"})
            return
        req = json.loads(self.rfile.read(int(self.headers.get("content-length", 0))) or b"{}")
        model = req.get("model")
        if model not in MODELS:
            self.reply(404, {"error": {"message": f"no model {model!r}", "type": "not_found"}})
            return
        text = f"served by {model}"
        base = {"id": "chatcmpl-1", "created": int(time.time()), "model": model}
        if not req.get("stream"):
            self.reply(200, {**base, "object": "chat.completion",
                             "choices": [{"index": 0, "finish_reason": "stop",
                                          "message": {"role": "assistant", "content": text}}],
                             "usage": {"prompt_tokens": 1, "completion_tokens": 3, "total_tokens": 4}})
            return
        self.send_response(200)
        self.send_header("content-type", "text/event-stream")
        self.end_headers()
        chunks = [{"role": "assistant", "content": ""}, {"content": text}]
        for i, delta in enumerate(chunks):
            c = {**base, "object": "chat.completion.chunk",
                 "choices": [{"index": 0, "delta": delta, "finish_reason": None}]}
            self.wfile.write(f"data: {json.dumps(c)}\n\n".encode())
        end = {**base, "object": "chat.completion.chunk",
               "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}],
               "usage": {"prompt_tokens": 1, "completion_tokens": 3, "total_tokens": 4}}
        self.wfile.write(f"data: {json.dumps(end)}\n\ndata: [DONE]\n\n".encode())

    def log_message(self, *a):
        pass


http.server.ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
