# Build the UES watch app (BB + voice notes) .prg with the API key baked in, for sideloading (needs Connect IQ SDK + device files; see watch/README.md)
watch-prg *devices:
    fnox exec -- watch/build.sh {{devices}}

# Run unit tests and build the debug APK in a throwaway Android SDK container (no local JDK/SDK needed); gradle args default to `test assembleDebug`
build *args='test assembleDebug':
    mkdir -p ~/.cache/ues-widget-gradle ~/.cache/ues-widget-gradle-dist
    docker run --rm -v "$PWD":/work -v ~/.cache/ues-widget-gradle:/root/.gradle -v ~/.cache/ues-widget-gradle-dist:/opt/gd -w /work ghcr.io/cirruslabs/android-sdk:35 bash -c '[ -x /opt/gd/gradle-8.11.1/bin/gradle ] || { curl -sL https://services.gradle.org/distributions/gradle-8.11.1-bin.zip -o /tmp/g.zip && unzip -q /tmp/g.zip -d /opt/gd; }; /opt/gd/gradle-8.11.1/bin/gradle --no-daemon {{args}}'
