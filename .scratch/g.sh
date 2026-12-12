#!/bin/sh
# usage: g.sh <TZ> <gradle args...>
export GRADLE_USER_HOME='Z:\gradle-user-home'
tz="$1"; shift
cd "C:/Users/tyson/rusty/claude-bridge/work/build/20261212T170001Z-score-complication-large-build-v6/flutter/android"
TZ="$tz" /z/gradle-user-home/wrapper/dists/gradle-9.3.1-all/9ot9r568e8zfvvd4mn8rbu1j0/gradle-9.3.1/bin/gradle --console=plain "$@"
