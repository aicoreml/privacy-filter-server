# Flowchart — Privacy Filter

## 1. Server Lifecycle

```
                    ┌──────────────┐
                    │  server.py   │
                    │  starts      │
                    └──────┬───────┘
                           │
                    ┌──────▼───────┐
                    │ spawn thread │
                    │ load_model() │
                    └──┬───────┬───┘
                       │       │
              ┌────────▼──┐    └──────────────────────┐
              │ download   │                           │
              │ model from │                    ┌──────▼──────┐
              │ HuggingFace│                    │ HTTPServer  │
              │ Hub (~500MB)│                   │ bind 0.0.0.0 │
              └─────┬──────┘                    │ :8765       │
                    │                           └──────┬──────┘
              ┌─────▼──────┐                          │
              │ MODEL_READY │◄─────────────────────────┘
              │ = True      │    serve_forever()
              └─────────────┘
```

## 2. Request Flow — `POST /api/sanitize`

```
 Client sends POST /api/sanitize
 { "text": "Hello, John Smith at john@example.com" }
                │
                ▼
       ┌────────────────┐
       │  Handler.do_   │
       │  POST()        │
       └───────┬────────┘
               │
               ▼
       ┌────────────────┐
       │  MODEL_READY?   │──No──▶ load_model() ──▶ send 503 if fail
       └───────┬────────┘
               │ Yes
               ▼
       ┌────────────────┐
       │  sanitize_text()│
       └───────┬────────┘
               │
      ┌────────▼────────┐
      │ TOKENIZER(text) │  → input_ids, attention_mask
      └────────┬────────┘
               │
      ┌────────▼────────┐
      │ MODEL(**inputs) │  → logits
      └────────┬────────┘
               │
      ┌────────▼────────┐
      │ argmax over     │  → label_ids per token
      │ logits          │
      └────────┬────────┘
               │
      ┌────────▼────────┐
      │ id2label lookup │  → BIO tags (B-email, I-email, O...)
      └────────┬────────┘
               │
      ┌────────▼────────┐
      │ Merge B-/I-     │  → entity spans {type, text, start, end}
      │ entities        │
      └────────┬────────┘
               │
      ┌────────▼────────┐
      │ Build HTML      │  text.find() → character offsets
      │ + entities[]    │  wrap matches in <span class="pii-*">
      └────────┬────────┘
               │
               ▼
       ┌────────────────┐
       │  Response JSON  │
       │  { html,        │
       │    entities,    │
       │    hits,        │
       │    latency_ms,  │
       │    types }      │
       └────────────────┘
```

## 3. Frontend Initialization

```
     index.html loads
           │
           ▼
  ┌─────────────────────┐
  │ import pipeline from │
  │ @huggingface/        │
  │ transformers@3.2.0   │
  └──────────┬──────────┘
             │
             ▼
  ┌─────────────────────┐
  │ pipeline('token-    │
  │ classification',    │
  │ 'openai/privacy-    │
  │ filter',            │
  │ {device:'webgpu',   │
  │  dtype:'q4'})       │
  └──────┬──────┬───────┘
         │      │
    ┌────▼──┐   └──────────────────────┐
    │ WebGPU│                          │
    │ OK    │                    ┌─────▼──────┐
    │       │                    │ WebGPU     │
    │ smoke │                    │ FAILS      │
    │ test  │                    │            │
    └───┬───┘                    │ fallback to│
        │                        │ server API │
        │                        └─────┬──────┘
        │                              │
  ┌─────▼──────┐              ┌────────▼────────┐
  │ classifier │              │ window._classifier│
  │ = pipeline │              │ = async (text) =>│
  │ object     │              │   fetch('/api/   │
  │            │              │   sanitize',...) │
  │ status:    │              │                  │
  │ 'Ready'    │              │ status:          │
  └─────┬──────┘              │ 'Ready (server)' │
        │                     └────────┬────────┘
        │                              │
        └──────────┬───────────────────┘
                   ▼
          ┌────────────────┐
          │ input listener │
          │ active         │
          └────────────────┘
```

## 4. Frontend Input → Output Flow

```
   User types / pastes / uploads file
                │
                ▼
   ┌────────────────────────┐
   │ inputEl 'input' event  │
   │ (200 ms debounce +     │
   │  AbortController)      │
   └───────────┬────────────┘
               │
               ▼
   ┌────────────────────────┐
   │ window._classifier?    │──No──▶ show error/loading msg
   └───────────┬────────────┘
               │ Yes
               ▼
   ┌────────────────────────┐
   │ _useServerHtml?        │
   └────┬──────────────┬────┘
        │ true         │ false
        ▼              ▼
   ┌──────────┐  ┌──────────────┐
   │ POST /api│  │ classifier(  │
   │ /sanitize│  │  text,       │
   │          │  │  {agg_       │
   │ returns  │  │  strategy:   │
   │ {html,   │  │  'simple'})  │
   │ entities}│  │              │
   └────┬─────┘  │ returns []   │
        │        │ of {entity_  │
        │        │ group, word, │
        │        │ start, end}  │
        │        └──────┬───────┘
        └───────┬───────┘
                ▼
   ┌────────────────────────┐
   │ window._lastText = text│
   │ window._lastResult =   │
   │   { entities, server } │
   └───────────┬────────────┘
               │
               ▼
   ┌────────────────────────┐
   │ showView(text,         │
   │   entities, serverData)│
   └────┬──────────────┬────┘
        │              │
   ┌────▼─────┐  ┌─────▼────┐
   │ viewMode │  │ viewMode │
   │=highlight│  │ =masked  │
   └────┬─────┘  └─────┬────┘
        │              │
        ▼              ▼
   ┌──────────┐  ┌──────────────┐
   │ render    │  │ renderMasked │
   │ Output()  │  │ ()           │
   │           │  │              │
   │ builds    │  │ builds HTML  │
   │ HTML with │  │ with [Label] │
   │ colored   │  │ tags instead │
   │ <span>    │  │ of original  │
   │ elements  │  │ text         │
   └────┬─────┘  └──────┬───────┘
        │              │
        ▼              ▼
   ┌──────────┐  ┌──────────────┐
   │ outputEl │  │ maskedEl     │
   │ .inner   │  │ .innerHTML   │
   │ HTML =   │  │ = masked     │
   │ result   │  │ result       │
   └──────────┘  └──────┬───────┘
                        │
                        ▼
                 ┌──────────────┐
                 │ Copy /        │
                 │ Download      │
                 │ buttons       │
                 │ visible       │
                 └──────────────┘
```

## 5. File Upload Flow

```
   User clicks 📂 Upload
      OR drags file onto input pane
                │
                ▼
   ┌────────────────────────┐
   │ fileInput.click()      │
   │ OR drop event fires    │
   └───────────┬────────────┘
               │
               ▼
   ┌────────────────────────┐
   │ FileReader             │
   │ .readAsText(file)      │
   └───────────┬────────────┘
               │
               ▼
   ┌────────────────────────┐
   │ fileInfo bar visible   │
   │ "file.txt (2.4 KB)"    │
   │                        │
   │ inputEl.value = text   │
   │ inputEl.dispatchEvent( │
   │   new Event('input'))  │
   └───────────┬────────────┘
               │
               ▼
   (continues to Input→Output flow above)
```

## 6. Download Flow

```
   User clicks ⬇ Download
                │
                ▼
   ┌────────────────────────┐
   │ Read window._lastText  │
   │ + window._lastResult   │
   │   .entities            │
   └───────────┬────────────┘
               │
               ▼
   ┌────────────────────────┐
   │ Build masked PLAIN     │
   │ text on-the-fly        │
   │ (not from DOM — works  │
   │  in any view mode)     │
   │                        │
   │ "Hello [Person] at     │
   │  [Email]"              │
   └───────────┬────────────┘
               │
               ▼
   ┌────────────────────────┐
   │ new Blob([plain],      │
   │   {type:'text/plain'}) │
   │                        │
   │ Create <a download>    │
   │ "file-masked.txt"      │
   └───────────┬────────────┘
               │
               ▼
   ┌────────────────────────┐
   │ a.click() → browser    │
   │ downloads file         │
   │ btn shows "⬇ Done"     │
   └────────────────────────┘
```

## 7. View Mode Toggle Flow

```
   User clicks Highlight / Masked button
                │
                ▼
   ┌────────────────────────┐
   │ viewMode = 'highlight' │
   │   or 'masked'          │
   │                        │
   │ Update button .active  │
   │ classes                │
   └───────────┬────────────┘
               │
               ▼
   ┌────────────────────────┐
   │ window._lastText       │
   │ && window._lastResult  │
   │ exist?                 │──No──▶ do nothing
   └───────────┬────────────┘
               │ Yes
               ▼
   ┌────────────────────────┐
   │ showView(text,         │
   │   entities, serverData)│
   │                        │
   │ Re-renders from stored │
   │ data — no re-inference │
   └────────────────────────┘
```
