#!/bin/sh
set -eu
cd "$(dirname "$0")"
for helper in learn remote-watch; do
    xcrun clang -O2 -Wall -Wextra -Wno-unused-parameter -fobjc-arc \
        "$helper.m" -framework Foundation -framework IOKit -o "$helper"
done
