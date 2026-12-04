#!/usr/bin/env python3
"""Find a valid Kagi session token in a local browser.

Maintainer helper for `ai-export archive --kagi`. It discovers Chrome, Vivaldi,
Edge, Firefox, and Safari profiles, reads only the Kagi session cookie
(`assistant_session`, or the legacy `kagi_session`), validates it against the
Kagi API, and keeps it in memory. On every platform it prefers the browser
that handles HTTPS links, then falls back to the default order. See
`secrets.md` for the project's single-token browser-session override.

Usage:
    ./scripts/kagi-session
    KAGI_SESSION="$(./scripts/kagi-session --print)" ./zig-out/bin/ai-export archive --kagi

Options:
    --print              Write the token to stdout. Refused for a terminal.
    --no-validate        Skip the Kagi API check (may pick an expired cookie).
    --browser=NAME       Narrow to chrome, vivaldi, edge, firefox, or safari.
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import json
import os
import platform
import plistlib
import shlex
import shutil
import sqlite3
import struct
import subprocess
import sys
import tempfile
import urllib.error
import urllib.request
from pathlib import Path

try:
    from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
    from cryptography.hazmat.primitives.ciphers.aead import AESGCM
    HAVE_CRYPTO = True
except ImportError:
    HAVE_CRYPTO = False

COOKIE_NAMES = ("assistant_session", "kagi_session")
API_URL = "https://assistant.kagi.com/api/conversations?limit=1"
SYSTEM = platform.system()
WARNINGS: set[str] = set()

CHROMIUM_BROWSERS = {
    "chrome": {
        "label": "Chrome",
        "paths": {
            "Darwin": "~/Library/Application Support/Google/Chrome",
            "Linux": (
                "~/.config/google-chrome",
                "~/.var/app/com.google.Chrome/config/google-chrome",
            ),
            "Windows": "%LOCALAPPDATA%/Google/Chrome/User Data",
        },
        "mac_service": ("Chrome Safe Storage", "Chrome"),
        "linux_apps": ("chrome", "google-chrome"),
    },
    "vivaldi": {
        "label": "Vivaldi",
        "paths": {
            "Darwin": "~/Library/Application Support/Vivaldi",
            "Linux": (
                "~/.config/vivaldi",
                "~/.var/app/com.vivaldi.Vivaldi/config/vivaldi",
            ),
            "Windows": "%LOCALAPPDATA%/Vivaldi/User Data",
        },
        "mac_service": ("Vivaldi Safe Storage", "Vivaldi"),
        "linux_apps": ("vivaldi", "vivaldi-bin"),
    },
    # The Edge profile path is verified on Windows. Other platform paths are omitted because they are not verified.
    "edge": {
        "label": "Edge",
        "paths": {
            "Windows": "%LOCALAPPDATA%/Microsoft/Edge/User Data",
        },
    },
}

DEFAULT_BROWSER_ORDER = ("chrome", "vivaldi", "edge", "firefox", "safari")

# LaunchServices bundle ids for the browsers this helper can read on macOS.
MACOS_BUNDLE_BROWSERS = {
    "com.apple.safari": "safari",
    "com.google.chrome": "chrome",
    "com.vivaldi.vivaldi": "vivaldi",
    "org.mozilla.firefox": "firefox",
}

FIREFOX_PATHS = {
    "Darwin": ("~/Library/Application Support/Firefox/Profiles",),
    "Linux": (
        "~/.mozilla/firefox",
        "~/.var/app/org.mozilla.firefox/.mozilla/firefox",
        "~/snap/firefox/common/.mozilla/firefox",
    ),
    "Windows": ("%APPDATA%/Mozilla/Firefox/Profiles",),
}

SAFARI_PATHS = (
    "~/Library/Cookies/Cookies.binarycookies",
    "~/Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies",
)

COOKIE_SQL = (
    "select host_key, name, encrypted_value from cookies "
    "where name in (?, ?) and host_key like '%kagi%' "
    "order by last_access_utc desc"
)


def normalize(path: str) -> Path:
    return Path(os.path.expandvars(os.path.expanduser(path)))


def macos_default_browser() -> str | None:
    """Map the HTTPS handler in LaunchServices to a browser we can read."""
    if SYSTEM != "Darwin":
        return None
    path = normalize("~/Library/Preferences/com.apple.LaunchServices/com.apple.launchservices.secure.plist")
    try:
        data = plistlib.loads(path.read_bytes())
    except (OSError, plistlib.InvalidFileException, ValueError):
        return None
    handlers = data.get("LSHandlers") if isinstance(data, dict) else None
    if not isinstance(handlers, list):
        return None
    # Role-all is the effective HTTPS handler; role-viewer only applies when no role-all entry exists.
    # Later rows supersede earlier ones. An unsupported default browser falls back to the fixed order.
    for role in ("LSHandlerRoleAll", "LSHandlerRoleViewer"):
        for handler in reversed(handlers):
            if not isinstance(handler, dict) or handler.get("LSHandlerURLScheme") != "https":
                continue
            bundle = handler.get(role)
            if isinstance(bundle, str):
                return MACOS_BUNDLE_BROWSERS.get(bundle.lower())
    return None


def windows_default_browser() -> str | None:
    """Map the HTTPS handler in the user's registry to a browser we can read."""
    if SYSTEM != "Windows":
        return None
    try:
        import winreg
    except ImportError:
        return None
    key_path = r"Software\Microsoft\Windows\Shell\Associations\UrlAssociations\https\UserChoice"
    try:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, key_path) as key:
            prog_id, _ = winreg.QueryValueEx(key, "ProgId")
    except OSError:
        return None
    value = str(prog_id).lower()
    if value.startswith(("msedge", "microsoftedge")):
        return "edge"
    if value.startswith(("chromehtml", "chromiumhtml")):
        return "chrome"
    if value.startswith("vivaldi"):
        return "vivaldi"
    if value.startswith("firefoxurl"):
        return "firefox"
    return None


def command_output(argv: tuple[str, ...]) -> str | None:
    try:
        result = subprocess.run(argv, capture_output=True, text=True, timeout=10)
    except (OSError, subprocess.SubprocessError):
        return None
    if result.returncode != 0:
        return None
    value = result.stdout.strip()
    return value or None


def linux_browser_from_desktop(desktop: str) -> str | None:
    value = desktop.lower()
    if "firefox" in value:
        return "firefox"
    if "google-chrome" in value or "google.chrome" in value or value.startswith("chrome-"):
        return "chrome"
    if "vivaldi" in value:
        return "vivaldi"
    if "microsoft-edge" in value or "microsoftedge" in value:
        return "edge"
    return None


def linux_browser_from_browser_env(value: str | None) -> str | None:
    """Map the first usable entry of the XDG colon-separated $BROWSER list."""
    if not value:
        return None
    for entry in value.split(":"):
        try:
            argv = shlex.split(entry)
        except ValueError:
            continue
        if not argv:
            continue
        name = os.path.basename(argv[0]).lower()
        if name in ("firefox", "firefox-esr"):
            return "firefox"
        if name in ("chrome", "google-chrome", "google-chrome-stable"):
            return "chrome"
        if name.startswith("vivaldi"):
            return "vivaldi"
        if name.startswith("microsoft-edge"):
            return "edge"
    return None


def linux_gio_default_browser() -> str | None:
    output = command_output(("gio", "mime", "x-scheme-handler/https"))
    if not output:
        return None
    for line in output.splitlines():
        # The default line is localized, but it is the only line with both a colon and a desktop id.
        if ":" not in line or ".desktop" not in line:
            continue
        desktop = line.rsplit(":", 1)[1].strip()
        if desktop.endswith(".desktop"):
            return desktop
    return None


def linux_default_browser() -> str | None:
    """Read the HTTPS handler from the desktop, then fall back to $BROWSER."""
    for argv in (
        ("xdg-settings", "get", "default-web-browser"),
        ("xdg-mime", "query", "default", "x-scheme-handler/https"),
    ):
        desktop = command_output(argv)
        browser = linux_browser_from_desktop(desktop) if desktop else None
        if browser:
            return browser
    desktop = linux_gio_default_browser()
    browser = linux_browser_from_desktop(desktop) if desktop else None
    if browser:
        return browser
    return linux_browser_from_browser_env(os.environ.get("BROWSER"))


def default_browser() -> str | None:
    if SYSTEM == "Darwin":
        return macos_default_browser()
    if SYSTEM == "Windows":
        return windows_default_browser()
    if SYSTEM == "Linux":
        return linux_default_browser()
    return None


def key_from_password(password: bytes) -> bytes:
    return hashlib.pbkdf2_hmac("sha1", password, b"saltysalt", 1003, 16)


def macos_key(service: str, account: str) -> bytes | None:
    try:
        result = subprocess.run(
            ["security", "find-generic-password", "-s", service, "-a", account, "-w"],
            capture_output=True,
            text=True,
            timeout=20,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if result.returncode != 0:
        return None
    return key_from_password(result.stdout.strip().encode())


def linux_key(apps: tuple[str, ...]) -> bytes | None:
    for app in apps:
        variants = (
            ["secret-tool", "lookup", "application", app],
            ["secret-tool", "lookup", "xdg:schema", "chrome_libsecret_os_crypt_password_v2", "application", app],
            ["secret-tool", "lookup", "xdg:schema", "chrome_libsecret_os_crypt_password_v2"],
        )
        for argv in variants:
            try:
                result = subprocess.run(argv, capture_output=True, text=True, timeout=20)
            except (OSError, subprocess.SubprocessError):
                continue
            if result.returncode == 0 and result.stdout.strip():
                return key_from_password(result.stdout.strip().encode())
    return key_from_password(b"peanuts")


def dpapi_decrypt(data: bytes) -> bytes | None:
    if SYSTEM != "Windows":
        return None
    import ctypes
    from ctypes import wintypes

    class DATA_BLOB(ctypes.Structure):
        _fields_ = [("cbData", wintypes.DWORD), ("pbData", ctypes.POINTER(ctypes.c_char))]

    buffer = ctypes.create_string_buffer(data)
    blob_in = DATA_BLOB(len(data), ctypes.cast(buffer, ctypes.POINTER(ctypes.c_char)))
    blob_out = DATA_BLOB()
    if not ctypes.windll.crypt32.CryptUnprotectData(
        ctypes.byref(blob_in), None, None, None, None, 1, ctypes.byref(blob_out)
    ):
        return None
    try:
        return ctypes.string_at(blob_out.pbData, blob_out.cbData)
    finally:
        ctypes.windll.kernel32.LocalFree(blob_out.pbData)


def windows_key(base: Path) -> bytes | None:
    try:
        local_state = json.loads((base / "Local State").read_text())
        encrypted = base64.b64decode(local_state["os_crypt"]["encrypted_key"])
    except (OSError, ValueError, KeyError, TypeError):
        return None
    if encrypted.startswith(b"DPAPI"):
        encrypted = encrypted[5:]
    return dpapi_decrypt(encrypted)


def strip_host_prefix(plain: bytes, host_key: str, db_version: int) -> bytes:
    if db_version >= 24:
        prefix = hashlib.sha256(host_key.encode()).digest()
        if plain.startswith(prefix):
            return plain[len(prefix):]
    return plain


def decrypt_cbc(encrypted: bytes, host_key: str, key: bytes, db_version: int) -> str | None:
    if not HAVE_CRYPTO or len(key) != 16 or not (encrypted.startswith(b"v10") or encrypted.startswith(b"v11")):
        return None
    decryptor = Cipher(algorithms.AES(key), modes.CBC(b" " * 16)).decryptor()
    try:
        plain = decryptor.update(encrypted[3:]) + decryptor.finalize()
    except ValueError:
        return None
    pad = plain[-1]
    if pad < 1 or pad > 16:
        return None
    plain = strip_host_prefix(plain[:-pad], host_key, db_version)
    try:
        return plain.decode("utf-8")
    except UnicodeDecodeError:
        return None


def decrypt_windows(encrypted: bytes, host_key: str, key: bytes | None, db_version: int) -> str | None:
    if not HAVE_CRYPTO:
        return None
    if encrypted.startswith(b"v20"):
        WARNINGS.add("Chrome's app-bound v20 cookie encryption is not supported; set KAGI_SESSION instead.")
        return None
    if encrypted.startswith((b"v10", b"v11")) and key:
        nonce = encrypted[3:15]
        try:
            plain = AESGCM(key).decrypt(nonce, encrypted[15:], None)
        except Exception:
            plain = dpapi_decrypt(encrypted[3:])
            if not plain:
                return None
    else:
        plain = dpapi_decrypt(encrypted)
        if not plain:
            return None
    plain = strip_host_prefix(plain, host_key, db_version)
    try:
        return plain.decode("utf-8")
    except UnicodeDecodeError:
        return None


def chromium_key(browser: dict, base: Path) -> bytes | None:
    if SYSTEM == "Darwin":
        service = browser.get("mac_service")
        return macos_key(*service) if service else None
    if SYSTEM == "Linux":
        apps = browser.get("linux_apps")
        return linux_key(apps) if apps else None
    if SYSTEM == "Windows":
        return windows_key(base)
    return None


def chromium_candidates(browser_id: str):
    browser = CHROMIUM_BROWSERS[browser_id]
    raw_paths = browser["paths"].get(SYSTEM)
    if not raw_paths:
        return
    if isinstance(raw_paths, str):
        raw_paths = (raw_paths,)
    for raw in raw_paths:
        base = normalize(raw)
        if not base.is_dir():
            continue
        key = chromium_key(browser, base)
        if key is None and SYSTEM != "Windows":
            WARNINGS.add(f"{browser['label']} safe-storage key unavailable; allow keychain access or set KAGI_SESSION.")
            continue
        for profile in sorted(base.iterdir()):
            if not profile.is_dir():
                continue
            for db in (profile / "Cookies", profile / "Network" / "Cookies"):
                if not db.is_file():
                    continue
                try:
                    con = sqlite3.connect(f"file:{db}?mode=ro", uri=True)
                    version = con.execute("select value from meta where key='version'").fetchone()
                    db_version = int(version[0]) if version else 0
                    rows = con.execute(COOKIE_SQL, COOKIE_NAMES).fetchall()
                    con.close()
                except (sqlite3.Error, OSError):
                    continue
                for host_key, name, encrypted in rows:
                    if SYSTEM == "Windows":
                        token = decrypt_windows(encrypted, host_key, key, db_version)
                    else:
                        token = decrypt_cbc(encrypted, host_key, key or b"", db_version)
                    if token:
                        yield browser["label"], name, token


def query_firefox_cookies(db: Path):
    sql = (
        "select host, name, value from moz_cookies "
        "where name in (?, ?) and host like '%kagi%' "
        "order by lastAccessed desc"
    )
    try:
        con = sqlite3.connect(f"file:{db}?mode=ro", uri=True, timeout=2)
        try:
            return con.execute(sql, COOKIE_NAMES).fetchall()
        finally:
            con.close()
    except sqlite3.OperationalError as error:
        # Firefox keeps an exclusive lock while running (and its newest cookie can still be in the WAL), so a read-only open can fail with "database is locked".
        # Copy the store into a private temporary directory and query only the Kagi rows there.
        if "locked" not in str(error).lower():
            return []
    except (sqlite3.Error, OSError):
        return []

    with tempfile.TemporaryDirectory(prefix="kagi-firefox-") as tmp:
        snapshot = Path(tmp) / "cookies.sqlite"
        try:
            shutil.copyfile(db, snapshot)
            for suffix in ("-wal", "-shm"):
                sidecar = db.with_name(db.name + suffix)
                if sidecar.is_file():
                    shutil.copyfile(sidecar, snapshot.with_name(snapshot.name + suffix))
        except OSError:
            return []
        try:
            con = sqlite3.connect(snapshot, timeout=2)
            try:
                return con.execute(sql, COOKIE_NAMES).fetchall()
            finally:
                con.close()
        except (sqlite3.Error, OSError):
            return []


def firefox_candidates():
    for raw in FIREFOX_PATHS.get(SYSTEM, ()):
        base = normalize(raw)
        if not base.is_dir():
            continue
        for db in sorted(base.glob("*/cookies.sqlite")):
            for _host, name, token in query_firefox_cookies(db):
                if token:
                    yield "Firefox", name, token


def read_binarycookies(data: bytes):
    if len(data) < 8 or data[:4] != b"cook":
        return
    pages = struct.unpack(">I", data[4:8])[0]
    if pages > 10000 or 8 + 4 * pages > len(data):
        return
    sizes = struct.unpack(f">{pages}I", data[8 : 8 + 4 * pages])
    offset = 8 + 4 * pages
    for size in sizes:
        page = data[offset : offset + size]
        offset += size
        if len(page) < 8:
            continue
        # Safari 2026 writes the page header and cookie fields little-endian, while the file header's page count and sizes remain big-endian.
        count = struct.unpack("<I", page[4:8])[0]
        if count > 10000 or 8 + 4 * count > len(page):
            continue
        offsets = struct.unpack(f"<{count}I", page[8 : 8 + 4 * count])
        for cookie_offset in offsets:
            cookie = page[cookie_offset:]
            if len(cookie) < 56:
                continue
            fields = struct.unpack("<IIIIIIIII", cookie[:36])
            cookie_size = fields[0]
            if cookie_size < 56 or cookie_size > len(cookie):
                continue
            domain_offset, name_offset, path_offset, value_offset = fields[4:8]
            if max(domain_offset, name_offset, path_offset, value_offset) >= cookie_size:
                continue
            cookie = cookie[:cookie_size]
            def text(start: int) -> str:
                end = cookie.find(b"\0", start)
                if end < 0:
                    return ""
                return cookie[start:end].decode("utf-8", "replace")
            name = text(name_offset)
            domain = text(domain_offset)
            value = text(value_offset)
            if name in COOKIE_NAMES and "kagi" in domain and value:
                yield name, value


def safari_candidates():
    if SYSTEM != "Darwin":
        return
    for raw in SAFARI_PATHS:
        path = normalize(raw)
        if not path.is_file():
            continue
        try:
            data = path.read_bytes()
        except OSError:
            continue
        for name, token in read_binarycookies(data):
            yield "Safari", name, token


def validate(token: str) -> bool:
    request = urllib.request.Request(
        API_URL,
        headers={
            "Accept": "application/json",
            "Cookie": f"assistant_session={token}; kagi_session={token}",
            "User-Agent": "ai-export/kagi-session",
        },
    )
    try:
        with urllib.request.urlopen(request, timeout=20) as response:
            return response.status == 200
    except (urllib.error.HTTPError, urllib.error.URLError, TimeoutError, OSError):
        return False


def candidates(selected: str | None):
    if selected is not None:
        order = (selected,)
    else:
        order = list(DEFAULT_BROWSER_ORDER)
        preferred = default_browser()
        if preferred in order:
            order.remove(preferred)
            order.insert(0, preferred)
    for browser in order:
        if browser in ("chrome", "vivaldi", "edge"):
            yield from chromium_candidates(browser)
        elif browser == "firefox":
            yield from firefox_candidates()
        elif browser == "safari":
            yield from safari_candidates()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--print", action="store_true", dest="print_token", help="write the token to stdout")
    parser.add_argument("--no-validate", action="store_true", help="skip the Kagi API check")
    parser.add_argument("--browser", choices=("chrome", "vivaldi", "edge", "firefox", "safari"), help="only inspect one browser")
    args = parser.parse_args()

    if args.print_token and sys.stdout.isatty():
        print("refusing to write a secret to a terminal; use command substitution", file=sys.stderr)
        return 2

    for browser, name, token in candidates(args.browser):
        if not args.no_validate and not validate(token):
            continue
        if args.print_token:
            sys.stdout.write(token)
        else:
            print(f"found valid Kagi session in {browser} ({name})")
        return 0

    if not HAVE_CRYPTO and args.browser in (None, "chrome", "vivaldi", "edge"):
        print(
            "Chromium cookie decryption needs the Python cryptography package: "
            "python3 -m pip install cryptography",
            file=sys.stderr,
        )
    for warning in sorted(WARNINGS):
        print(warning, file=sys.stderr)
    print(
        "no valid Kagi session cookie found. Sign in to https://assistant.kagi.com "
        "in Chrome, Vivaldi, Edge, Firefox, or Safari, or set KAGI_SESSION yourself.",
        file=sys.stderr,
    )
    return 1


if __name__ == "__main__":
    raise SystemExit(main())