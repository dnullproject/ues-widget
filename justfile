# Build the UES watch app (BB + voice notes) .prg with the API key baked in, for sideloading (needs Connect IQ SDK + device files; see watch/README.md)
watch-prg *devices:
    fnox exec -- watch/build.sh {{devices}}

# Run the watch app's queue unit tests in the headless simulator (needs Connect IQ SDK, device files and docker)
watch-test:
    watch/test.sh

# Run unit tests and build the debug APK in a throwaway Android SDK container (no local JDK/SDK needed); gradle args default to `test assembleDebug`
build *args='test assembleDebug':
    mkdir -p ~/.cache/ues-widget-gradle ~/.cache/ues-widget-gradle-dist
    docker run --rm -v "$PWD":/work -v ~/.cache/ues-widget-gradle:/root/.gradle -v ~/.cache/ues-widget-gradle-dist:/opt/gd -w /work ghcr.io/cirruslabs/android-sdk:35 bash -c '[ -x /opt/gd/gradle-8.11.1/bin/gradle ] || { curl -sL https://services.gradle.org/distributions/gradle-8.11.1-bin.zip -o /tmp/g.zip && unzip -q /tmp/g.zip -d /opt/gd; }; /opt/gd/gradle-8.11.1/bin/gradle --no-daemon {{args}}'

# Build the watch face .prg (Aurora) into face/bin/ (needs Connect IQ SDK + fenix847mm device files)
face-prg:
    face/build.sh

# Build the watch face with the UES API key baked in (fnox), for sideloading to a real watch
face-prg-personal:
    fnox exec -- face/build.sh

# Package the watch face as aurora.iq for a Connect IQ Store beta upload (no API key inside)
face-iq:
    face/package.sh

# Build the watch face and screenshot it in the headless simulator: just face-shot [out.png] [wait seconds]
face-shot out='face/bin/shot.png' wait='20': face-prg
    sim/shot.sh face/bin/aurora.prg {{out}} fenix847mm {{wait}}
