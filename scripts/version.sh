#!/bin/bash
# Single source of truth for the Fledge release version.
# Sourced by build_app.sh and make_dmg.sh; executed directly it prints the
# version. build_app.sh compiles the version into FledgeBuildInfo.swift and
# stamps Info.plist from it, so this is the only file to edit on a release.

FLEDGE_VERSION="1.2.4"
FLEDGE_BUILD="16"

if [ "${BASH_SOURCE[0]:-$0}" = "$0" ]; then
    printf '%s\n' "${FLEDGE_VERSION}"
fi
