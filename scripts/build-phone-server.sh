#!/bin/sh
# Rebuilds Resources/overdive-phone.jar from PhoneServer/. Run only after changing the Java; the jar is committed.
set -eu
cd "$(dirname "$0")/.."

SDK="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
JAVA_HOME="${JAVA_HOME:-/Applications/Android Studio.app/Contents/jbr/Contents/Home}"
export JAVA_HOME
ANDROID_JAR=$(ls "$SDK"/platforms/android-*/android.jar | sort -V | tail -1)
D8=$(ls "$SDK"/build-tools/*/d8 | sort -V | tail -1)

OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
"$JAVA_HOME/bin/javac" --release 11 -nowarn -classpath "$ANDROID_JAR" -d "$OUT/classes" PhoneServer/*.java
"$D8" --release --min-api 26 --lib "$ANDROID_JAR" --output "$OUT" $(find "$OUT/classes" -name '*.class')
# A fixed timestamp keeps the jar byte-identical across rebuilds, so phones only receive real changes.
touch -t 198001010000 "$OUT/classes.dex"
rm -f Resources/overdive-phone.jar
(cd "$OUT" && zip -q -X "$OLDPWD/Resources/overdive-phone.jar" classes.dex)
ls -l Resources/overdive-phone.jar
