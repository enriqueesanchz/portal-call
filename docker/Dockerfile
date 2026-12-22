# Everything needed to build: Go, the Android SDK and NDK, gomobile, Gradle.
FROM golang:1.26-bookworm
RUN apt-get update && apt-get install -y --no-install-recommends \
      openjdk-17-jdk-headless unzip && rm -rf /var/lib/apt/lists/*

ENV ANDROID_HOME=/opt/android ANDROID_NDK_HOME=/opt/android/ndk/28.2.13676358
ARG CMDLINE_TOOLS=13114758
RUN curl -fsSLo /tmp/t.zip https://dl.google.com/android/repository/commandlinetools-linux-${CMDLINE_TOOLS}_latest.zip && \
    mkdir -p $ANDROID_HOME/cmdline-tools && unzip -q /tmp/t.zip -d $ANDROID_HOME/cmdline-tools && \
    mv $ANDROID_HOME/cmdline-tools/cmdline-tools $ANDROID_HOME/cmdline-tools/latest && rm /tmp/t.zip && \
    yes | $ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager --licenses >/dev/null && \
    $ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager \
      "platform-tools" "platforms;android-36" "build-tools;36.0.0" "ndk;28.2.13676358" >/dev/null

ARG GRADLE=9.9.4
RUN curl -fsSLo /tmp/g.zip https://services.gradle.org/distributions/gradle-${GRADLE}-bin.zip && \
    unzip -q /tmp/g.zip -d /opt && ln -s /opt/gradle-${GRADLE}/bin/gradle /usr/local/bin/ && rm /tmp/g.zip

ARG GOMOBILE=v0.0.0-20261210021432-8278c22f72ca
RUN GOBIN=/usr/local/bin GOMODCACHE=/tmp/mod GOCACHE=/tmp/build go install \
      golang.org/x/mobile/cmd/gomobile@$GOMOBILE golang.org/x/mobile/cmd/gobind@$GOMOBILE && \
    rm -rf /tmp/mod /tmp/build && mkdir -p /cache && chmod 1777 /cache

ENV HOME=/cache/home GOMODCACHE=/cache/mod GOCACHE=/cache/build GOPATH=/cache/gopath \
    GRADLE_USER_HOME=/cache/gradle ANDROID_USER_HOME=/cache/android
WORKDIR /w/portal-call
