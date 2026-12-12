"""HTTP between Eti's own helpers on this Mac (stdlib only).

urllib follows the system proxy by default, also for 127.0.0.1 on some setups, so mail text could reach a company
proxy. Every call to this machine goes through `open_url`: no proxy and no redirect, so nothing meant for this Mac
(text or launch token) is passed on. Calls to other hosts, such as OpenAI, keep urllib's normal proxy behaviour.
"""
from __future__ import annotations

import hmac
import urllib.request
from typing import Any, Dict
from urllib.parse import urlsplit

HOSTS = ("127.0.0.1", "localhost", "::1")


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args: Any, **kwargs: Any) -> None:  # a local server must not send us elsewhere
        return None


_direct = urllib.request.build_opener(urllib.request.ProxyHandler({}), _NoRedirect)


def is_local(url: str) -> bool:
    try:
        return urlsplit(url).hostname in HOSTS
    except ValueError:
        return False


def open_url(request: urllib.request.Request, timeout: float) -> Any:
    if is_local(request.full_url):
        return _direct.open(request, timeout=timeout)
    return urllib.request.urlopen(request, timeout=timeout)  # noqa: S310 (configured endpoint)


def headers(url: str, token: str = "") -> Dict[str, str]:
    """JSON headers for the local API. The launch token is never sent to another machine."""
    out = {"Content-Type": "application/json"}
    if token and is_local(url):
        out["Authorization"] = "Bearer " + token
    return out


def authorized(header: Any, token: str) -> bool:
    """Constant-time check of an Authorization header against this launch's token."""
    value = header or ""
    return bool(token) and value.isascii() and hmac.compare_digest(value, "Bearer " + token)
