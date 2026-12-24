#!/bin/bash
# Offline after the first download. No APK, Android emulator or radio access.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
root=$(cd ../../.. && pwd)
lib="${WORK:-$root/build-work}/native-kotlin"
mkdir -p "$lib"
lib=$(cd "$lib" && pwd)
tmp=$(mktemp -d "$lib/build.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
java_cmd="${JAVA_HOME:+$JAVA_HOME/bin/}java"
compiler=""
artifact() {
    local group=$1 name=$2 version=$3 ext=$4 sha=$5
    local jar="$lib/$name.jar"
    if [[ ! -s "$jar" ]]; then
        local url="https://repo.maven.apache.org/maven2/${group//.//}/$name/$version/$name-$version.$ext"
        curl --proto '=https' -fsS --max-time 300 --retry 2 "$url" -o "$tmp/$name.$ext"
        if [[ "$ext" = aar ]]; then
            unzip -p "$tmp/$name.aar" classes.jar >"$tmp/$name.jar"
        fi
        jar="$tmp/$name.jar"
    fi
    # Hash the actual Java input (classes.jar for AARs). Do not execute other
    # files that happen to be present in the same cache directory.
    if [[ $(shasum -a 256 "$jar" | cut -d' ' -f1) != "$sha" ]]; then
        echo "Wrong SHA-256 for $name $version" >&2
        exit 1
    fi
    if [[ "$jar" != "$lib/$name.jar" ]]; then mv "$jar" "$lib/$name.jar"; fi
    compiler="${compiler:+$compiler:}$lib/$name.jar"
}

artifact org.jetbrains.kotlin kotlin-stdlib 2.1.0 jar d6f91b7b0f306cca299fec74fb7c34e4874d6f5ec5b925a0b4de21901e119c3f
artifact org.jetbrains.kotlin kotlin-compiler-embeddable 2.1.0 jar c1b139a6f251c3b99e92befa326cb75d93a001d74c3ac601155a8cdb0d253783
artifact org.jetbrains.kotlin kotlin-script-runtime 2.1.0 jar 15a2b82119e9f145ea028029bd31166584648a419157c20948c124fa33d40e50
artifact org.jetbrains.kotlin kotlin-daemon-embeddable 2.1.0 jar 6aa581bd53c3500e380e4bb6b2407f6d233910012f425349c2ed5a8ddbe29eac
artifact org.jetbrains.kotlin kotlin-reflect 1.6.10 jar 3277ac102ae17aad10a55abec75ff5696c8d109790396434b496e75087854203
artifact org.jetbrains.intellij.deps trove4j 1.0.20200330 jar c5fd725bffab51846bf3c77db1383c60aaaebfe1b7fe2f00d23fe1b7df0a439d
artifact org.jetbrains annotations 26.0.2-1 jar 2037be378980d3ba9333e97955f3b2cde392aa124d04ca73ce2eee6657199297
artifact org.jetbrains.kotlinx kotlinx-coroutines-core-jvm 1.10.1 jar 069c5988633230e074ec0d39321ec3cdaa4547c49e90ba936c63d8fc91c8c00d
artifact org.jetbrains.kotlinx kotlinx-coroutines-android 1.10.1 jar bc5e60e0e61842558dd19c52bdd24882d40b001e6b1beaea9c4120af7b95ba1c
artifact no.nordicsemi.android mcumgr-core 2.7.4 aar b327e0465c1b19facedf76747cd8bbf54116e6108504ba8ed2dab229e2f3a3a0
artifact no.nordicsemi.android mcumgr-ble 2.7.4 aar 29004a3c594890654f7342d06dbfd7762f4a9d9ab699ef4b54e1a42bc9b17854
artifact no.nordicsemi.android ble 2.11.0 aar 0f42e76bfa868179804fde0484edbb69aa68ecf8988fc54b61a867b450bc9573
artifact junit junit 4.13.2 jar 8e495b634469d64fb8acfa3495a065cbacc8a0fff55ce1e31007be4c16dc57d3
artifact org.hamcrest hamcrest-core 1.3 jar 66fdef91e9739348df7a096aa384a5685f4e875584cce89386a7a47251c4d8e9
artifact org.json json 20240303 jar 3cf6cd6892e32e2b4c1c39e0f52f5248a2f5b37646fdfbb79a66b46b618414ed
artifact org.robolectric android-all 16-robolectric-13921718 jar 8b74a0a137330658d2f33f0dc715d42734f74ba8b2d7014fc2e95aa40d3f682d

cp="$lib/json.jar:$lib/junit.jar:$lib/hamcrest-core.jar:$lib/kotlin-stdlib.jar:$lib/kotlinx-coroutines-core-jvm.jar:$lib/kotlinx-coroutines-android.jar:$lib/annotations.jar:$lib/mcumgr-core.jar:$lib/mcumgr-ble.jar:$lib/ble.jar:$lib/android-all.jar"
classes=()
while IFS= read -r path; do
    path=${path#src/test/java/}
    path=${path%.kt}
    classes+=("${path//\//.}")
done < <(find src/test/java -name '*Test.kt' | LC_ALL=C sort)
[[ ${#classes[@]} -gt 0 ]]
"$java_cmd" -Xmx1960m -cp "$compiler" org.jetbrains.kotlin.cli.jvm.K2JVMCompiler \
    -jvm-target 11 -no-stdlib -no-reflect -classpath "$cp" \
    -d "$tmp/tests.jar" src/main/java src/test/java
"$java_cmd" -Xmx768m -cp "$tmp/tests.jar:$cp" org.junit.runner.JUnitCore "${classes[@]}"
