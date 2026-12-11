# Local Runner & Integration (`app/`)

One-command local startup in `MOCK_MODE=true` (zero keys, zero Docker required):

```bash
python app/start_local.py
```

Starts:
- **Pip API** on `http://127.0.0.1:8000` (`API_PORT + PORT_OFFSET`)
- **Static preview server** on `http://127.0.0.1:3000` (`WEB_PORT + PORT_OFFSET`) serving:
  - Pip desktop pill preview: `http://127.0.0.1:3000/desktop/pill-preview.html`
  - Marble Invoice Desk: `http://127.0.0.1:3000/docs/marble-reference/upstream/app/index.html`
