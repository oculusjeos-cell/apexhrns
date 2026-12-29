"""Fails if a signed bundle lost something its entitlements file asks for. The log is public, so it prints
key names, and values only for the push environment and the debug flag.

  python3 scripts/check-entitlements.py archived|exported BUNDLE ENTITLEMENTS_FILE|-
"""
import plistlib, subprocess, sys
from pathlib import Path

stage, bundle, source = sys.argv[1:]
ident = plistlib.loads((Path(bundle) / "Info.plist").read_bytes())["CFBundleIdentifier"]
if subprocess.run(["codesign", "--verify", "--strict", bundle], capture_output=True).returncode:
    sys.exit(f"error: {ident} ({stage}) has no valid signature")
raw = subprocess.run(["codesign", "-d", "--entitlements", "-", "--xml", bundle], capture_output=True).stdout
have = plistlib.loads(raw) if raw.strip() else {}
want = plistlib.loads(Path(source).read_bytes()) if source != "-" else {}
missing = [key for key in want if key not in have]
for group in want.get("keychain-access-groups", []):
    name = group.replace("$(AppIdentifierPrefix)", ".")
    if not any(g.endswith(name) for g in have.get("keychain-access-groups", [])):
        missing.append("keychain group " + name[1:])
print(f"{ident} ({stage}): " + (", ".join(sorted(have)) or "no entitlements"))
if missing:
    sys.exit(f"error: {ident} ({stage}) lost " + ", ".join(missing))
if stage == "exported":
    values = {key: have.get(key) for key in ("aps-environment", "get-task-allow") if key in have or key in want}
    print(f"{ident} values: " + ", ".join(f"{key} = {str(value).lower()}" for key, value in values.items()))
    if "aps-environment" in want and have["aps-environment"] != "production":
        sys.exit(f"error: {ident} is not signed for production push")
    if have.get("get-task-allow"):
        sys.exit(f"error: {ident} is signed for debugging")
