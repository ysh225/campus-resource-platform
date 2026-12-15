#!/usr/bin/env bash
# Build one immutable directory from a Git revision, independent of local edits.
set -euo pipefail
ref=${1:?Usage: package.sh REF OUTPUT_DIRECTORY CHANGE_SUMMARY}
output=${2:?Missing output directory}
changes=${3:?Missing release summary}
sha=$(git rev-parse --verify --end-of-options "$ref^{commit}")
mkdir -p "$output"
output=$(cd "$output" && pwd)
if [[ -e "$output/$sha" ]]; then
  echo "Release already exists: $sha" >&2
  exit 1
fi
work=$(mktemp -d "$output/.build.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir "$work/src" "$work/release"
git archive "$sha" backend frontend compose.yaml deploy scripts | tar -xf - -C "$work/src"
cd "$work/src"
dest="$work/release"
docker run --rm -v "$PWD/backend:/src:ro" -v "$dest:/release" \
  -v "${MAVEN_CACHE_VOLUME:-campus-release-maven}:/root/.m2" \
  maven:3.9-eclipse-temurin-21 sh -ec '
    cp -R /src /tmp/backend
    cd /tmp/backend
    mvn -B -DskipTests package
    for module in bootstrap platform-service seat-service approval-service repair-service; do
      cp "$module"/target/*-exec.jar "/release/${module%-service}.jar"
    done
  '
npm --prefix frontend ci
npm --prefix frontend run build

mkdir "$dest/deploy" "$dest/scripts"
cp compose.yaml "$dest/"
cp deploy/{web.conf,provision-services.sh,service-grants.sql} "$dest/deploy/"
cp scripts/smoke*.py "$dest/scripts/"
cp -R frontend/dist "$dest/"
cd "$dest"
python3 - "$ref" "$sha" "$changes" <<'PY'
import json
import sys
from pathlib import Path

release = dict(version=sys.argv[1], commit=sys.argv[2], changes=[sys.argv[3]])
Path("version.json").write_text(json.dumps(release, ensure_ascii=False) + "\n", encoding="utf-8")
PY
find . -type f ! -name SHA256SUMS -print0 | xargs -0 sha256sum > SHA256SUMS
mv "$dest" "$output/$sha"
echo "Release directory: $output/$sha"
