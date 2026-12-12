"""Shared foreground-app policy for Teach Eti and the local text watcher."""
from __future__ import annotations

import os

# Keep in step with ActivityTrail.swift. Also exclude the host, including renamed builds.
PRIVATE_BUNDLES = (
    "dev.pip.native", "com.apple.passwords", "com.apple.keychainaccess", "com.apple.loginwindow",
    "com.apple.securityagent", "com.1password.", "com.agilebits.", "com.bitwarden.", "com.lastpass.",
    "com.dashlane.", "org.keepassxc.", "com.keepassium.", "com.markmcguill.strongbox", "com.callpod.keepermac",
    "in.sinew.enpass", "me.proton.pass", "com.nordpass.",
)
PRIVATE_NAMES = {"etc.", "etc", "pip", "passwords", "passwörter", "keychain access", "schlüsselbundverwaltung",
                 "loginwindow", "securityagent", "1password", "bitwarden", "keepassxc", "lastpass", "dashlane"}


def key(name):
    value = (name or "").strip().casefold()
    return "preview" if value == "vorschau" else value


def permitted(name, apps, all_apps=False):
    value = key(name)
    return bool(value and value != "*" and value not in PRIVATE_NAMES
                and (all_apps is True or any(key(a) == value for a in apps)))


def public_process(pid, bundle):
    return pid not in (os.getpid(), os.getppid()) and not (bundle or "").casefold().startswith(PRIVATE_BUNDLES)


def selected(front, apps, all_apps=False):
    return bool(front and permitted(front.localizedName(), apps, all_apps)
                and public_process(front.processIdentifier(), front.bundleIdentifier()))


def secure_role(*values):
    return any("secure" in str(v).casefold() or "password" in str(v).casefold() for v in values)
