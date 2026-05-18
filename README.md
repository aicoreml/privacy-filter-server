# Privacy Filter — Live PII Detection & Masking

A real-time **personally identifiable information (PII)** detection and masking tool that runs inference using OpenAI's `privacy-filter` model. Paste text or upload a file, and the app highlights detected PII in color and produces a safe-to-share masked version.

## Features

- **Live detection** — type or paste text, see PII highlighted in real time (200 ms debounce)
- **8 PII types** detected: email, phone, person name, address, URL, account number, date, secret
- **Dual view modes** — toggle between **Highlight** (colored underlines) and **Masked** (`[Email]`, `[Phone]` tags)
- **Copy to clipboard** — one-click copy of the masked plain text
- **File upload** — drag & drop or click to upload `.txt`, `.csv`, `.json`, `.md`, `.log`, `.xml` files
- **Download masked** — saves the masked output as `filename-masked.txt`
- **Network accessible** — binds to `0.0.0.0`, reachable from other devices on the LAN
- **Dark UI** — developer-friendly monospace terminal aesthetic

## Architecture

```
┌─────────────────────────────────────────────────────┐
│  Browser (index.html)                               │
│  ┌──────────────────────────┐  ┌─────────────────┐  │
│  │ Transformers.js (WebGPU) │  │ Server Fallback  │  │
│  │ pipeline('token-         │  │ POST /api/       │  │
│  │ classification',         │  │ sanitize         │  │
│  │ openai/privacy-filter)   │  │                  │  │
│  └──────────┬───────────────┘  └────────┬─────────┘  │
│             └──────────┬───────────────┘             │
│                        ▼                             │
│               renderOutput() / renderMasked()        │
│               showView() — toggle Highlight/Masked   │
└─────────────────────────────────────────────────────┘
                         │
                         ▼
┌─────────────────────────────────────────────────────┐
│  Python Backend (server.py)                         │
│  ┌─────────────────────────────────────────────┐    │
│  │ HuggingFace transformers                     │    │
│  │ AutoModelForTokenClassification              │    │
│  │ openai/privacy-filter (GPT-2 + token head)  │    │
│  └─────────────────────────────────────────────┘    │
│  GET  /api/status  →  model ready/loading state     │
│  POST /api/sanitize →  JSON { text } → { html,      │
│                         entities, hits, latency_ms } │
└─────────────────────────────────────────────────────┘
```

The frontend first tries to run the model **client-side** via Transformers.js with WebGPU. If that fails (e.g., no WebGPU support), it falls back to making HTTP requests to the Python server.

## Project Files

| File | Purpose |
|------|---------|
| `server.py` | Python HTTP server + HuggingFace inference |
| `index.html` | Full frontend UI (HTML + CSS + JS) |
| `test.mjs` | Quick smoke test for Transformers.js pipeline |
| `debug.html` | Debug page for pipeline API inspection |

## Quick Start

### 1. Create virtual environment & install dependencies

```bash
cd privacy-filter-demo
python3 -m venv venv
./venv/bin/pip install transformers torch
```

### 2. Start the server

```bash
./venv/bin/python3 server.py
```

First run downloads the model from HuggingFace (~500 MB for GPT-2 based weights). Wait for `[Privacy Filter] Model ready.`

### 3. Open in browser

```
http://localhost:8765
```

Or from another device on the LAN: `http://<your-ip>:8765`

### 4. Use it

- **Type/paste** text containing PII into the left pane
- **Upload** a file via the 📂 button or drag & drop onto the input area
- **Toggle** between Highlight and Masked views
- **Copy** the masked text or **Download** it as a file

## API Endpoints

### `GET /api/status`

```json
{ "ready": true, "loading": false }
```

### `POST /api/sanitize`

**Request:**
```json
{ "text": "Contact John at john@example.com" }
```

**Response:**
```json
{
  "html": "Contact <span class=\"pii-name\" ...>John</span> at <span class=\"pii-email\" ...>john@example.com</span>",
  "entities": [
    { "type": "private_person", "word": "John", "start": 8, "end": 12 },
    { "type": "private_email", "word": "john@example.com", "start": 16, "end": 32 }
  ],
  "hits": 2,
  "latency_ms": 145,
  "types": ["private_person", "private_email"]
}
```

## PII Labels

| Model Label | Display Name | Color |
|-------------|-------------|-------|
| `private_email` | Email | `#ef4444` |
| `private_phone` | Phone | `#f59e0b` |
| `private_person` | Person | `#22c55e` |
| `private_address` | Address | `#3b82f6` |
| `private_url` | URL | `#a855f7` |
| `account_number` | Account Number | `#ec4899` |
| `private_date` | Date | `#facc15` |
| `secret` | Secret | `#facc15` |

## Model

[`openai/privacy-filter`](https://huggingface.co/openai/privacy-filter) — a GPT-2 based model with a token classification head, trained to identify 8 categories of PII in text.

## License

MIT
