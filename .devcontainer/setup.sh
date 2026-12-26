#!/usr/bin/env bash
set -Eeuo pipefail

MC_VERSION="26.4.1"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

mkdir -p tools jar extracted decompiled logs

echo "[1/6] Checking Python and Java tools..."
sudo apt-get update
sudo apt-get install -y python3 ca-certificates curl unzip

echo "[2/6] Resolving Minecraft and exact mod versions..."
python3 - <<'PY'
import json, urllib.request, pathlib, sys

ROOT = pathlib.Path(".")
UA = "minecraft-tv-box-codespaces-setup/1.0"
def get(url):
    req = urllib.request.Request(url, headers={"User-Agent": UA})
    with urllib.request.urlopen(req, timeout=60) as r:
        return json.load(r)

manifest = get("https://piston-meta.mojang.com/mc/game/version_manifest_v2.json")
version = next((v for v in manifest["versions"] if v["id"] == "26.4.1"), None)
if not version:
    print("ERROR: Minecraft 26.4.1 was not found in Mojang's version manifest.")
    sys.exit(2)
meta = get(version["url"])
client = meta.get("downloads", {}).get("client", {})
if not client.get("url"):
    print("ERROR: Mojang metadata has no client download for 26.4.1.")
    sys.exit(2)

(ROOT / "tools" / "minecraft-metadata.json").write_text(json.dumps(meta, indent=2))
(ROOT / "tools" / "minecraft-client-url.txt").write_text(client["url"] + "\n")
major = meta.get("javaVersion", {}).get("majorVersion")
(ROOT / "tools" / "required-java.txt").write_text(str(major or "") + "\n")
print("Minecraft:", version["id"], "| required Java:", major or "not specified")

projects = {
    "iris": "YL57xq9U",
    "fabric-api": "P7dR8mSH",
    "sodium": "AANobbMI",
    "controlify": "DOUdJVEm",
}
for name, project in projects.items():
    versions = get(f"https://api.modrinth.com/v2/project/{project}/version")
    candidates = [
        v for v in versions
        if "26.4.1" in v.get("game_versions", [])
        and "fabric" in [x.lower() for x in v.get("loaders", [])]
    ]
    if not candidates:
        print(f"SKIP {name}: no Fabric release explicitly listing Minecraft 26.4.1")
        continue
    candidates.sort(key=lambda v: (v.get("version_type") == "release", v.get("date_published", "")), reverse=True)
    chosen = candidates[0]
    files = chosen.get("files", [])
    file = next((f for f in files if f.get("primary")), files[0] if files else None)
    if not file or not file.get("url"):
        print(f"SKIP {name}: version has no downloadable file")
        continue
    dest = ROOT / "jar" / file.get("filename", f"{name}.jar")
    req = urllib.request.Request(file["url"], headers={"User-Agent": UA})
    with urllib.request.urlopen(req, timeout=120) as r:
        data = r.read()
    if not data.startswith(b"PK"):
        raise RuntimeError(f"{name}: downloaded file is not a ZIP/JAR")
    dest.write_bytes(data)
    (ROOT / "tools" / f"{name}-selected-version.txt").write_text(
        f'{chosen.get("version_number")} | {chosen.get("id")} | {file.get("filename")}\n'
    )
    print(f"Downloaded {name}: {file.get('filename')}")

# Download the official Minecraft client.
url = (ROOT / "tools" / "minecraft-client-url.txt").read_text().strip()
req = urllib.request.Request(url, headers={"User-Agent": UA})
with urllib.request.urlopen(req, timeout=180) as r:
    data = r.read()
if not data.startswith(b"PK"):
    raise RuntimeError("Minecraft client download is not a valid JAR")
(ROOT / "jar" / "minecraft-client-26.4.1.jar").write_bytes(data)
print("Downloaded Minecraft client:", len(data), "bytes")
PY

echo "[3/6] Installing the Java version required by this Minecraft build..."
JAVA_MAJOR="$(cat tools/required-java.txt)"
if [ -n "$JAVA_MAJOR" ] && { ! command -v java >/dev/null 2>&1 || "$(java -version 2>&1 | head -n 1 | sed -E 's/.*version "([0-9]+).*/\1/')" -lt "$JAVA_MAJOR"; }; then
  sudo apt-get install -y "openjdk-${JAVA_MAJOR}-jdk"
fi
java -version

echo "[4/6] Downloading CFR and Fabric Installer..."
curl -fL --retry 3 "https://www.benf.org/other/cfr/cfr-0.152.jar" -o tools/cfr.jar
curl -fL --retry 3 "https://maven.fabricmc.net/net/fabricmc/fabric-installer/2.0.1/fabric-installer-2.0.1.jar" -o jar/fabric-installer-2.0.1.jar

echo "Attempting to install Fabric Loader into .minecraft..."
if java -jar jar/fabric-installer-2.0.1.jar client -mcversion "$MC_VERSION" -dir .minecraft -noprofile; then
  echo "Fabric Loader installation completed."
else
  echo "WARNING: Fabric Installer could not install Loader for $MC_VERSION; see installer output."
fi

echo "[5/6] Extracting and decompiling all valid JARs..."
for file in jar/*.jar; do
  [ -f "$file" ] || continue
  name="$(basename "$file" .jar)"
  echo "Processing $file"
  if unzip -tq "$file" >/dev/null 2>&1; then
    mkdir -p "extracted/$name" "decompiled/$name"
    unzip -oq "$file" -d "extracted/$name"
    if ! java -jar tools/cfr.jar "$file" --outputdir "decompiled/$name" >"logs/$name-cfr.log" 2>&1; then
      echo "WARNING: CFR had errors for $name; see logs/$name-cfr.log"
    fi
  else
    echo "WARNING: Invalid JAR, skipped: $file"
  fi
done

echo "[6/6] Summary"
find jar -maxdepth 1 -type f -printf '%f (%s bytes)\n' | sort
echo "Extracted: extracted/"
echo "Decompiled: decompiled/"
echo "Logs: logs/"
echo "Setup complete. Downloaded JARs and generated sources are ignored by Git."
