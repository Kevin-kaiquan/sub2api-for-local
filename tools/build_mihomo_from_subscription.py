#!/usr/bin/env python3
"""Build a local Mihomo config from a VPN subscription link for Sub2API.

This turns any subscription link that a VPN manager (v2rayN / Clash / Mihomo /
sing-box GUIs) can consume into a self-contained Mihomo config that exposes a
single local mixed proxy port. Sub2API then routes all outbound traffic through
that port via HTTP_PROXY / HTTPS_PROXY / ALL_PROXY.

Two subscription styles are supported automatically:

1. Clash / Mihomo YAML subscriptions (contain a top-level ``proxies:`` list).
   The proxies are embedded directly into the generated config.
2. Everything else (base64 blob, or a plain http(s) link that returns base64 /
   a node list: vless://, vmess://, trojan://, ss://, hysteria2://, ...).
   These are wired in through Mihomo's native ``proxy-providers`` so Mihomo
   itself fetches and refreshes them - no third-party parser needed.

Usage:
    python build_mihomo_from_subscription.py \
        --subscription "https://example.com/sub?token=..." \
        --output E:/sub2api-local/config/mihomo-sub2api.yaml \
        --port 17890 \
        [--select "Japan"]   # optional substring to pin one node/group
"""

import argparse
import base64
import json
import sys
import urllib.request
from pathlib import Path

try:
    import yaml
except ImportError:
    sys.stderr.write(
        "PyYAML is required. Install it with: pip install pyyaml\n"
    )
    sys.exit(2)


USER_AGENT = "clash-verge/v2.4.2"  # subscription servers gate on a clash-like UA


def is_url(value: str) -> bool:
    v = value.strip().lower()
    return v.startswith("http://") or v.startswith("https://")


def fetch(url: str) -> bytes:
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=30) as resp:
        return resp.read()


def looks_like_clash_yaml(text: str) -> bool:
    stripped = text.lstrip()
    if not stripped:
        return False
    try:
        data = yaml.safe_load(text)
    except Exception:
        return False
    return isinstance(data, dict) and isinstance(data.get("proxies"), list)


def try_base64_decode(text: str) -> str | None:
    compact = "".join(text.split())
    if not compact:
        return None
    # URL-safe and standard base64, tolerant of missing padding.
    for altchars in (None, b"-_"):
        candidate = compact.replace("-", "+").replace("_", "/") if altchars is None else compact
        padded = candidate + "=" * (-len(candidate) % 4)
        try:
            raw = base64.b64decode(padded, validate=False)
            decoded = raw.decode("utf-8", errors="strict")
            if "://" in decoded:
                return decoded
        except Exception:
            continue
    return None


def base_config(port: int) -> dict:
    return {
        "mixed-port": port,
        "allow-lan": False,
        "bind-address": "127.0.0.1",
        "ipv6": False,
        "mode": "rule",
        "log-level": "info",
        "unified-delay": True,
        "tcp-concurrent": True,
        "dns": {
            "enable": True,
            "ipv6": False,
            "listen": "127.0.0.1:0",
            "enhanced-mode": "fake-ip",
            "nameserver": ["223.5.5.5", "119.29.29.29", "1.1.1.1"],
        },
    }


def build_from_clash(data: dict, port: int, select: str | None) -> dict:
    proxies = [p for p in data.get("proxies") or [] if isinstance(p, dict)]
    if not proxies:
        raise RuntimeError("Subscription YAML has no usable proxies")

    if select:
        needle = select.casefold().replace(" ", "")
        filtered = [
            p for p in proxies
            if needle in str(p.get("name", "")).casefold().replace(" ", "")
        ]
        if not filtered:
            names = [str(p.get("name", "")) for p in proxies]
            raise RuntimeError(
                f"No proxy name contains {select!r}. Available: {names}"
            )
        proxies = filtered

    names = [str(p["name"]) for p in proxies]
    config = base_config(port)
    config["proxies"] = proxies
    config["proxy-groups"] = [
        {
            "name": "SUB2API",
            "type": "url-test" if len(names) > 1 else "select",
            "proxies": names,
            "url": "https://www.gstatic.com/generate_204",
            "interval": 300,
            "tolerance": 50,
        }
    ]
    config["rules"] = ["MATCH,SUB2API"]
    return config


def build_from_provider(subscription: str, port: int, provider_path: Path) -> dict:
    """Wire the subscription in as a Mihomo proxy-provider (Mihomo fetches it)."""
    config = base_config(port)
    config["proxy-providers"] = {
        "sub2api-sub": {
            "type": "http",
            "url": subscription,
            "path": "./providers/sub2api-sub.yaml",
            "interval": 3600,
            "health-check": {
                "enable": True,
                "url": "https://www.gstatic.com/generate_204",
                "interval": 300,
            },
        }
    }
    config["proxies"] = []
    config["proxy-groups"] = [
        {
            "name": "SUB2API",
            "type": "url-test",
            "use": ["sub2api-sub"],
            "url": "https://www.gstatic.com/generate_204",
            "interval": 300,
            "tolerance": 50,
        }
    ]
    config["rules"] = ["MATCH,SUB2API"]
    return config


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--subscription", required=True,
                        help="Subscription URL, base64 blob, or path to a saved subscription file")
    parser.add_argument("--output", required=True)
    parser.add_argument("--port", type=int, default=17890)
    parser.add_argument("--select", default=None,
                        help="Optional substring to pin a single node (Clash YAML subs only)")
    parser.add_argument("--workdir", default=None,
                        help="Mihomo working dir (its -d path). Inline provider files are "
                             "written here so Mihomo accepts them as a safe path. "
                             "Defaults to the output config's folder.")
    args = parser.parse_args()

    output = Path(args.output)
    sub = args.subscription.strip()
    # Mihomo rejects file-provider paths outside its working dir, so anything we
    # write to disk for it must live under --workdir and be referenced relatively.
    workdir = Path(args.workdir) if args.workdir else output.parent

    # Resolve the subscription content into text (when we can inspect it).
    raw_text = None
    is_remote = is_url(sub)
    if is_remote:
        try:
            raw_text = fetch(sub).decode("utf-8", errors="replace")
        except Exception as exc:
            # Cannot fetch now (e.g. proxy not up yet). Fall back to provider mode
            # so Mihomo fetches it at runtime.
            sys.stderr.write(f"warn: could not pre-fetch subscription ({exc}); using proxy-provider mode\n")
    else:
        p = Path(sub)
        if p.exists():
            raw_text = p.read_text(encoding="utf-8", errors="replace")
        else:
            raw_text = sub  # treat the argument itself as inline content

    config = None
    if raw_text is not None:
        if looks_like_clash_yaml(raw_text):
            config = build_from_clash(yaml.safe_load(raw_text), args.port, args.select)
            mode = "clash-yaml"
        else:
            decoded = try_base64_decode(raw_text)
            if decoded and is_remote:
                # It's a node-list subscription; let Mihomo handle it via provider.
                config = build_from_provider(sub, args.port, output.parent)
                mode = "proxy-provider(base64)"
            elif decoded:
                # Inline base64 node list, no URL to hand to Mihomo -> write nodes
                # into a provider file under Mihomo's working dir. Mihomo only
                # accepts provider paths inside -d, so use a relative path.
                prov_dir = workdir / "providers"
                prov_dir.mkdir(parents=True, exist_ok=True)
                prov_file = prov_dir / "sub2api-sub.txt"
                prov_file.write_text(decoded, encoding="utf-8")
                config = base_config(args.port)
                config["proxy-providers"] = {
                    "sub2api-sub": {
                        "type": "file",
                        "path": "./providers/sub2api-sub.txt",
                        "health-check": {
                            "enable": True,
                            "url": "https://www.gstatic.com/generate_204",
                            "interval": 300,
                        },
                    }
                }
                config["proxies"] = []
                config["proxy-groups"] = [{
                    "name": "SUB2API", "type": "url-test", "use": ["sub2api-sub"],
                    "url": "https://www.gstatic.com/generate_204",
                    "interval": 300, "tolerance": 50,
                }]
                config["rules"] = ["MATCH,SUB2API"]
                mode = "proxy-provider(inline-base64)"
            elif is_remote:
                config = build_from_provider(sub, args.port, output.parent)
                mode = "proxy-provider(raw-url)"

    if config is None:
        if is_remote:
            config = build_from_provider(sub, args.port, output.parent)
            mode = "proxy-provider(fallback)"
        else:
            raise RuntimeError(
                "Could not interpret the subscription. Provide a subscription URL, "
                "a Clash YAML file, or a base64 node list."
            )

    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(
        yaml.safe_dump(config, allow_unicode=True, sort_keys=False),
        encoding="utf-8",
    )
    print(json.dumps({"mode": mode, "port": args.port, "output": str(output)}, ensure_ascii=False))


if __name__ == "__main__":
    main()
