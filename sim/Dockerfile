FROM ubuntu:22.04
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
    libwebkit2gtk-4.0-37 libsoup2.4-1 libjpeg8 libusb-1.0-0 libsecret-1-0 \
    openjdk-17-jre-headless xvfb imagemagick xdotool x11-utils fonts-dejavu-core ca-certificates \
 && rm -rf /var/lib/apt/lists/*
