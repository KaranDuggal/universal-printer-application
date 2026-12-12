#!/usr/bin/env bash
# Launch MyPrinter in development mode (Linux desktop).
set -euo pipefail
cd "$(dirname "$0")"
exec fvm flutter run -d linux "$@"
