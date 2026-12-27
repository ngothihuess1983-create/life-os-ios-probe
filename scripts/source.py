#!/usr/bin/env python3
"""Generate an AltStore Classic compatible source.json for Life OS P0 Probe."""

import argparse
import datetime
import json
import os
from pathlib import Path


def build_source(
    version: str,
    build_version: str,
    base_url: str,
    ipa_path: Path,
    flavor: str,
) -> dict:
    base = base_url.rstrip("/")
    size_bytes = ipa_path.stat().st_size
    today_iso = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    entitlements = []
    privacy = {
        "NSLocalNetworkUsageDescription": "Life OS 需要访问家庭局域网以与本机 Windows Hub 双向同步生活记录与实时通知。"
    }
    if flavor == "full":
        entitlements = [
            "com.apple.security.application-groups",
            "com.apple.developer.healthkit",
        ]
        privacy["NSHealthShareUsageDescription"] = (
            "Life OS 仅只读读取你的睡眠样本，用于本地记录作息并在无数据时保持未知状态。"
        )

    return {
        "name": "Life OS Personal Source",
        "subtitle": "Local-first personal iOS Life OS (P0 Probe)",
        "description": "Personal OTA distribution source for AltStore Classic / SideStore.",
        "identifier": "com.savepoint26.lifeos.source",
        "iconURL": f"{base}/icon.png",
        "tintColor": "#1C1C1E",
        "apps": [
            {
                "name": "Life OS",
                "bundleIdentifier": "com.savepoint26.lifeos.probe",
                "developerName": "savepoint26",
                "subtitle": "本地优先生活记录 + 局域网同步探针",
                "localizedDescription": "个人自用 Life OS P0 真机探针：验证免费重签、动态 ALTAppGroups、Widget 快照、AppIntents、HealthKit 与局域网双端同步。",
                "iconURL": f"{base}/icon.png",
                "tintColor": "#1C1C1E",
                "category": "lifestyle",
                "versions": [
                    {
                        "version": version,
                        "buildVersion": build_version,
                        "date": today_iso,
                        "localizedDescription": f"P0 Probe ({flavor}) automated build.",
                        "downloadURL": f"{base}/{ipa_path.name}",
                        "size": size_bytes,
                        "minOSVersion": "18.0",
                    }
                ],
                "appPermissions": {
                    "entitlements": entitlements,
                    "privacy": privacy,
                },
            }
        ],
        "news": [],
    }


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--version", default="0.1.0")
    parser.add_argument("--build-version", default="1")
    parser.add_argument("--base-url", required=True, help="Direct HTTPS/LAN base URL hosting the IPA & icon")
    parser.add_argument("--ipa", required=True, type=Path)
    parser.add_argument("--flavor", choices=["base", "full"], default="full")
    parser.add_argument("--out", required=True, type=Path)
    args = parser.parse_args()

    payload = build_source(
        version=args.version,
        build_version=args.build_version,
        base_url=args.base_url,
        ipa_path=args.ipa,
        flavor=args.flavor,
    )
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"[source.py] wrote {args.out} ({os.path.getsize(args.out)} bytes)")


if __name__ == "__main__":
    main()
