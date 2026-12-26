#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
bash build-patched.sh
bash scripts/package-beta.sh
