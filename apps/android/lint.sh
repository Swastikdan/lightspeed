#!/bin/bash
set -eu
cd "$(dirname "$0")"
sdk=${ANDROID_HOME:-/opt/homebrew/share/android-commandlinetools}
"$sdk/cmdline-tools/latest/bin/lint" --exitcode --quiet --sources src --classpath .native-build/classes .
