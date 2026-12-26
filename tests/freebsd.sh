#!/bin/sh
# the test programs on a real FreeBSD in a virtual machine (opt in, slow); see tests/freebsd.py
exec python3 -I "$(dirname "$0")/freebsd.py" "$@"
