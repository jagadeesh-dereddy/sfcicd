#!/usr/bin/env bash
# ------------------------------------------------------------------
# build-delta.sh
# Builds a delta deployment folder using plain git diff — no plugins.
#
# Usage:   ./scripts/build-delta.sh <BASE_REF> <HEAD_REF>
# Output:  changed-sources/           -> folder to deploy from
#          delta-manifest.txt         -> list of changed files (log)
#          deleted-files.txt          -> deleted metadata (needs manual
#                                        destructiveChanges handling)
#          runTests.txt               -> derived Apex test classes
# Exit:    Sets HAS_CHANGES=true/false in $GITHUB_OUTPUT
# ------------------------------------------------------------------
set -euo pipefail

BASE_REF="${1:?Base ref required (e.g. origin/develop)}"
HEAD_REF="${2:-HEAD}"
SOURCE_DIR="force-app"
OUT_DIR="changed-sources"

rm -rf "$OUT_DIR" delta-manifest.txt deleted-files.txt runTests.txt
mkdir -p "$OUT_DIR"

MERGE_BASE=$(git merge-base "$BASE_REF" "$HEAD_REF")
echo "Merge base: $MERGE_BASE"

# --- 1. Added / Copied / Modified / Renamed files -----------------
git diff --diff-filter=ACMR --name-only "$MERGE_BASE" "$HEAD_REF" -- "$SOURCE_DIR" > delta-manifest.txt || true

# --- 2. Deleted files (cannot be deployed; flag for destructive) --
git diff --diff-filter=D --name-only "$MERGE_BASE" "$HEAD_REF" -- "$SOURCE_DIR" > deleted-files.txt || true

if [[ ! -s delta-manifest.txt && ! -s deleted-files.txt ]]; then
  echo "No metadata changes detected under $SOURCE_DIR."
  echo "HAS_CHANGES=false" >> "${GITHUB_OUTPUT:-/dev/null}"
  exit 0
fi

# --- 3. Copy changed files preserving structure, incl. companions -
copy_with_companion () {
  local f="$1"
  [[ -f "$f" ]] || return 0
  mkdir -p "$OUT_DIR/$(dirname "$f")"
  cp "$f" "$OUT_DIR/$f"

  # Companion -meta.xml for content files, and vice versa
  if [[ "$f" == *"-meta.xml" ]]; then
    local content="${f%-meta.xml}"
    [[ -f "$content" ]] && cp "$content" "$OUT_DIR/$content"
  else
    local meta="${f}-meta.xml"
    [[ -f "$meta" ]] && cp "$meta" "$OUT_DIR/$meta"
  fi

  # Bundle-based metadata (LWC, Aura, ExperienceBundle, StaticResource
  # folders, WaveTemplates) must be deployed as a whole bundle.
  if [[ "$f" =~ /(lwc|aura|experiences|waveTemplates)/([^/]+)/ ]]; then
    local bundle_dir
    bundle_dir=$(echo "$f" | sed -E 's#^(.*/(lwc|aura|experiences|waveTemplates)/[^/]+)/.*#\1#')
    mkdir -p "$OUT_DIR/$bundle_dir"
    cp -r "$bundle_dir/." "$OUT_DIR/$bundle_dir/"
  fi
}

while IFS= read -r file; do
  copy_with_companion "$file"
done < delta-manifest.txt

# --- 4. Derive Apex test classes for changed classes/triggers -----
# Convention: MyClass -> MyClassTest or MyClass_Test (adjust to your org).
touch runTests.txt
while IFS= read -r file; do
  if [[ "$file" =~ /classes/([A-Za-z0-9_]+)\.cls$ || "$file" =~ /triggers/([A-Za-z0-9_]+)\.trigger$ ]]; then
    name="${BASH_REMATCH[1]}"
    for candidate in "${name}Test" "${name}_Test" "Test${name}"; do
      if find "$SOURCE_DIR" -name "${candidate}.cls" -print -quit | grep -q .; then
        echo "$candidate" >> runTests.txt
      fi
    done
    # A test class itself changed? Run it.
    if [[ "$name" =~ Test ]]; then echo "$name" >> runTests.txt; fi
  fi
done < delta-manifest.txt
sort -u runTests.txt -o runTests.txt

echo "---- Changed files ----";  cat delta-manifest.txt
echo "---- Deleted files ----";  cat deleted-files.txt || true
echo "---- Derived tests ----";  cat runTests.txt || true

if [[ -s deleted-files.txt ]]; then
  echo "::warning::Deleted metadata detected. Handle via a destructiveChanges.xml deployment (see docs/destructive-changes)."
fi

echo "HAS_CHANGES=true" >> "${GITHUB_OUTPUT:-/dev/null}"
