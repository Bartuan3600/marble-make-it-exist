# Team-Start — marble-make-it-exist

Repo: https://github.com/Bartuan3600/marble-make-it-exist (privat). Regeln: [AGENTS.md](../AGENTS.md).

## Für Teammates (maxihuang123-svg, nkai7, mert-ayv)
1. **Einladung annehmen:** GitHub → Benachrichtigungen / E-Mail → "Accept invitation" (Repo ist privat, du siehst es erst danach).
2. Tools prüfen/installieren: `git`, `gh`, `python3`, `node`, `pnpm`, `uv` (und `tmux` falls du FirstMate nutzt).
3. Selbst einloggen (nie Tokens/Passwörter im Chat): `gh auth login`
4. Klonen und prüfen:
   ```sh
   gh repo clone Bartuan3600/marble-make-it-exist
   cd marble-make-it-exist
   ./scripts/doctor.sh
   ```
5. `.env` lokal aus `.env.example` kopieren (`cp .env.example .env`). Keys kommen von Sparsh out-of-band. `.env` wird **nie** committet. Default `MOCK_MODE=true` läuft ohne Keys.
6. Arbeiten: nie direkt auf `main`. Aufgaben kommen später als Issues; dann `./scripts/claim.sh <issue-id>` (eigener Worktree), am Ende `./scripts/finish-pr.sh`.
7. Deadline: Sa 12.12. 23:59 CET, Feature-Freeze ca. 20:30 CET.

## FirstMate lokal auf Sparshs Laptop starten (genau EIN aktiver FirstMate!)
```sh
gh auth status || gh auth login
git clone https://github.com/kunchenguid/firstmate ~/firstmate && git clone https://github.com/Bartuan3600/marble-make-it-exist ~/marble-make-it-exist
cd ~/firstmate
claude    # oder: grok --trust   (der Agent liest AGENTS.md und übernimmt)
```
Dann dem First Mate sagen: *"Projekt ~/marble-make-it-exist hinzufügen (private Repo Bartuan3600/marble-make-it-exist, Modus direct-PR)."* Voraussetzungen: tmux, git, gh (eingeloggt). FirstMate postet nichts ohne Freigabe.

## Übergabe an die Box (wenn Sparsh nach Hause geht)
1. **Lokalen FirstMate zuerst stoppen:** laufende Crew-Tasks abschließen/mergen lassen oder pausieren, dann Session beenden (`Ctrl-C`/`/exit`; `tmux ls` prüfen, FirstMate-Sessions beenden). Alle Branches/PRs pushen.
2. **`main` syncen:** `cd ~/marble-make-it-exist && git checkout main && git pull --ff-only` — nichts Ungepushtes zurücklassen (`git status`, `git worktree list`).
3. **Box-FirstMate starten:** Box-Agent (Hackathon Bot) bitten: *"FirstMate auf der Box übernehmen"*. Auf der Box liegt `/workspace/firstmate` bereit (nicht gestartet), Repo-Klon ggf. neu ziehen: `cd /workspace/marble-make-it-exist && git pull --ff-only`.
4. **Nie zwei aktive FirstMates gleichzeitig** — Rückweg Box → Laptop genauso: erst Box-FirstMate stoppen, dann lokal starten.

## Tech-Hinweise
- Computer-Use-Starter (Playwright vs. Cua + Docker) ist noch **offen**, wird im Team entschieden.
- Langfuse ist von Anfang an vorgesehen (Keys in `.env`, siehe `.env.example`).
