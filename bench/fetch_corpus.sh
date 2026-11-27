#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CORPUS_DIR="$ROOT_DIR/bench/corpus"
mkdir -p "$CORPUS_DIR" "$ROOT_DIR/bench/results"

fetch_repo() {
    local name="$1"
    local url="$2"
    local target="$CORPUS_DIR/$name"
    if [ -d "$target/.git" ]; then
        echo "==> Updating $name in $target"
        git -C "$target" pull --ff-only
    else
        echo "==> Cloning $name into $target"
        git clone --depth 1 "$url" "$target"
    fi
}

fetch_repo "php-src" "https://github.com/php/php-src.git"
fetch_repo "wordpress" "https://github.com/WordPress/WordPress.git"
