#!/usr/bin/env bash
# Git Bash can resolve python3 to a Microsoft Store shortcut.
cd "${CLAUDE_PROJECT_DIR:-.}" || exit 0
command -v gh >/dev/null || exit 0
case "$(command -v python3)" in
  ""|*/WindowsApps/*) interpreter=python ;;
  *) interpreter=python3 ;;
esac
command -v "$interpreter" >/dev/null || exit 0
exec "$interpreter" -I .claude/hooks/agent_chat.py "$@"
