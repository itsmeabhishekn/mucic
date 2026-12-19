"""Writes source.json, an AltStore/SideStore source that points at this build.

SideStore reads it to install mucic and to offer each new build as an update.
"""
import datetime
import json
import os
import re
import subprocess

build = os.environ["BUILD"]
repo = os.environ["REPO"]
sha = os.environ.get("SHA", "")[:7]
version = re.search(r'MARKETING_VERSION:\s*"([^"]+)"', open("project.yml").read()).group(1)
size = os.path.getsize("mucic.ipa")
notes = subprocess.run(["git", "log", "-1", "--format=%s"], capture_output=True, text=True).stdout.strip()

source = {
    "name": "mucic",
    "identifier": "com.itsmeabhishekn.mucic.source",
    "subtitle": "A dark, minimal offline music player.",
    "sourceURL": f"https://github.com/{repo}/releases/latest/download/source.json",
    "website": f"https://github.com/{repo}",
    "tintColor": "#4FD9CC",
    "apps": [{
        "name": "mucic",
        "bundleIdentifier": "com.itsmeabhishekn.mucic",
        "developerName": repo.split("/")[0],
        "subtitle": "Offline music player",
        "localizedDescription": "A dark, minimal music player for the songs on your iPhone: gapless playback, crossfade, equalizer, synced lyrics, visualizers, ambient mode and Wi-Fi transfer.",
        "iconURL": f"https://raw.githubusercontent.com/{repo}/main/Mucic/Assets.xcassets/AppIcon.appiconset/icon-1024.png",
        "tintColor": "#4FD9CC",
        "category": "entertainment",
        "versions": [{
            "version": version,
            "buildVersion": build,
            "date": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
            "localizedDescription": f"Build {build} ({sha}): {notes}",
            "downloadURL": f"https://github.com/{repo}/releases/download/build-{build}/mucic.ipa",
            "size": size,
            "minOSVersion": "26.0",
        }],
        "appPermissions": {
            "entitlements": [],
            "privacy": {
                "NSLocalNetworkUsageDescription": "mucic uses your local network for Wi-Fi Transfer, so your computer can send songs to your iPhone.",
            },
        },
    }],
    "news": [],
}
json.dump(source, open("source.json", "w"), indent=2)
print(json.dumps(source, indent=2))
