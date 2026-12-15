#!/usr/bin/env bash
# Launch Universal Printer Application in development mode (Linux desktop).
set -euo pipefail
cd "$(dirname "$0")"
exec fvm flutter run -d linux "$@"
