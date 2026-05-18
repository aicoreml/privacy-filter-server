#!/usr/bin/env python3
"""
Privacy Filter — Python backend
Serves a live PII detection UI, runs inference via HuggingFace transformers.
"""

import http.server
import json
import threading
from pathlib import Path

MODEL = None
TOKENIZER = None
MODEL_LOADING = False
MODEL_READY = False

def load_model():
    global MODEL, TOKENIZER, MODEL_LOADING, MODEL_READY
    if MODEL_LOADING or MODEL_READY:
        return
    MODEL_LOADING = True
    print("[Privacy Filter] Loading model...")
    try:
        from transformers import AutoTokenizer, AutoModelForTokenClassification
        TOKENIZER = AutoTokenizer.from_pretrained("openai/privacy-filter")
        MODEL = AutoModelForTokenClassification.from_pretrained("openai/privacy-filter")
        MODEL_READY = True
        print("[Privacy Filter] Model ready.")
    except Exception as e:
        print(f"[Privacy Filter] Model load failed: {e}")
        raise

def escape_html(s):
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")

def sanitize_text(text):
    import time

    # Graceful no-op for empty / whitespace-only text
    if not text or not text.strip():
        return {
            "html": "",
            "entities": [],
            "hits": 0,
            "latency_ms": 0,
            "types": [],
        }

    t0 = time.perf_counter()

    inputs = TOKENIZER(text, return_tensors="pt", truncation=True, max_length=2048)
    outputs = MODEL(**inputs)
    predictions = outputs.logits.argmax(dim=-1)[0]
    tokens = TOKENIZER.convert_ids_to_tokens(inputs.input_ids[0])
    label_ids = predictions.tolist()
    id2label = MODEL.config.id2label

    hits = []
    seq_len = inputs.input_ids.shape[1]

    COLOR_MAP = {
        "private_email": "#ef4444", "private_phone": "#f59e0b", "private_person": "#22c55e",
        "private_address": "#3b82f6", "private_url": "#a855f7", "account_number": "#ec4899",
        "private_date": "#facc15", "secret": "#facc15",
    }
    CSS_MAP = {
        "private_email": "pii-email", "private_phone": "pii-phone", "private_person": "pii-name",
        "private_address": "pii-address", "private_url": "pii-ssn", "account_number": "pii-id",
        "private_date": "pii-other", "secret": "pii-other",
    }

    i = 0
    while i < seq_len:
        label_id = label_ids[i]
        label = id2label.get(label_id, "O")
        if label.startswith("B-"):
            entity_type = label[2:]
            word = tokens[i].replace("Ġ", " ").replace("Ċ", "\n")
            entity_tokens = [word]
            j = i + 1
            while j < seq_len:
                next_label = id2label.get(label_ids[j], "O")
                if next_label == f"I-{entity_type}":
                    t = tokens[j].replace("Ġ", " ").replace("Ċ", "\n")
                    entity_tokens.append(t)
                    j += 1
                else:
                    break
            entity_text = "".join(entity_tokens).strip()
            color = COLOR_MAP.get(entity_type, "#666")
            css = CSS_MAP.get(entity_type, "pii-unknown")
            hits.append({
                "type": entity_type,
                "text": entity_text,
                "color": color,
                "css": css,
                "start": i,
                "end": j,
            })
            i = j
        else:
            i += 1

    latency = round((time.perf_counter() - t0) * 1000)

    # Build highlighted HTML and resolve character offsets for entity positions
    sorted_hits = sorted(hits, key=lambda h: text.find(h["text"]))
    result = ""
    last_end = 0
    entities = []  # character-level positions for frontend masking

    for hit in sorted_hits:
        pos = text.find(hit["text"], last_end)
        if pos == -1:
            continue
        result += escape_html(text[last_end:pos])
        result += (
            f'<span class="{hit["css"]}" title="{hit["type"]}" '
            f'style="border-bottom:2px solid {hit["color"]}">'
            f'{escape_html(hit["text"])}</span>'
        )
        entities.append({
            "type": hit["type"],
            "word": hit["text"],
            "start": pos,
            "end": pos + len(hit["text"]),
        })
        last_end = pos + len(hit["text"])

    result += escape_html(text[last_end:])

    return {
        "html": result,
        "entities": entities,
        "hits": len(hits),
        "latency_ms": latency,
        "types": list(set(h["type"] for h in hits)),
    }

# ── HTTP server ──────────────────────────────────────────────

PORT = 8765
BASE_DIR = Path(__file__).parent

class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/" or self.path == "/index.html":
            self.serve_file("/index.html", "text/html")
        elif self.path == "/api/status":
            self.send_json({"ready": MODEL_READY, "loading": MODEL_LOADING})
        else:
            self.send_error(404)

    def do_POST(self):
        if self.path == "/api/sanitize":
            content_length = int(self.headers.get("Content-Length", 0))
            body = self.rfile.read(content_length).decode("utf-8")
            data = json.loads(body)
            text = data.get("text", "")

            if not MODEL_READY:
                try:
                    load_model()
                except Exception as e:
                    self.send_json({"error": str(e)}, status=503)
                    return

            try:
                result = sanitize_text(text)
                self.send_json(result)
            except Exception as e:
                self.send_json({"error": str(e)}, status=500)
        else:
            self.send_error(404)

    def send_json(self, data, status=200):
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Access-Control-Allow-Origin", "*")
        self.end_headers()
        self.wfile.write(json.dumps(data).encode())

    def serve_file(self, path, mime):
        full = BASE_DIR / path.lstrip("/")
        if not full.exists():
            full = BASE_DIR / "index.html"
        self.send_response(200)
        self.send_header("Content-Type", mime)
        self.end_headers()
        self.wfile.write(full.read_bytes())

    def log_message(self, fmt, *args):
        print(f"[{self.log_date_time_string()}] {fmt % args}")

if __name__ == "__main__":
    threading.Thread(target=lambda: load_model(), daemon=True).start()
    server = http.server.HTTPServer(("0.0.0.0", PORT), Handler)
    print(f"[Privacy Filter] Serving on http://0.0.0.0:{PORT}")
    server.serve_forever()