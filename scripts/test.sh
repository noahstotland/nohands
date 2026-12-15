#!/bin/sh
# Run the test suite. With Xcode installed this is plain `swift test`. With only the Command Line Tools,
# SwiftPM does not look in the folder that holds Swift Testing, so this adds the search paths for it.
# Extra arguments pass through: scripts/test.sh --filter CommandGrammarTests
set -eu
cd "$(dirname "$0")/.."

# --disable-keychain: SwiftPM otherwise asks the keychain for github.com credentials before it downloads
# FluidAudio's binary artifact, and that prompt hangs a shell nobody is watching.
set -- --disable-keychain "$@"

dev_dir="$(xcode-select -p 2>/dev/null || true)"
case "$dev_dir" in
  */CommandLineTools)
    frameworks="$dev_dir/Library/Developer/Frameworks"
    libs="$dev_dir/Library/Developer/usr/lib"
    if [ ! -d "$frameworks/Testing.framework" ]; then
      echo "scripts/test.sh: no Swift Testing in $frameworks; install Xcode or newer Command Line Tools" >&2
      exit 1
    fi
    exec swift test \
      -Xswiftc -F -Xswiftc "$frameworks" \
      -Xlinker -F -Xlinker "$frameworks" \
      -Xlinker -rpath -Xlinker "$frameworks" \
      -Xlinker -L -Xlinker "$libs" \
      -Xlinker -rpath -Xlinker "$libs" \
      "$@"
    ;;
  *)
    exec swift test "$@"
    ;;
esac
