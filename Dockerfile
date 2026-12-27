# Index server for Ubuntu. The build stage has the Swift toolchain.
# The runtime stage keeps the Swift libraries the binary needs for HTTPS, ffmpeg for thumbnail frames, and yt-dlp.
FROM swift:6.2-noble AS build

RUN apt-get update \
    && apt-get install -y --no-install-recommends libsqlite3-dev \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /src
COPY Package.swift ./
COPY Sources ./Sources
COPY Tests ./Tests
COPY linux ./linux
RUN swift build -c release --product YouTubeDLIndexServer

FROM swift:6.2-noble-slim

RUN apt-get update \
    && apt-get install -y --no-install-recommends libsqlite3-0 ca-certificates curl ffmpeg \
    && rm -rf /var/lib/apt/lists/*

# yt-dlp asks YouTube for tags, comments, and thumbnails. The server copies it into the data volume and keeps that copy
# up to date, so this one only has to be good enough to start with.
RUN set -eu; \
    case "$(dpkg --print-architecture)" in arm64) name=yt-dlp_linux_aarch64 ;; *) name=yt-dlp_linux ;; esac; \
    release=https://github.com/yt-dlp/yt-dlp/releases/latest/download; \
    mkdir -p /usr/local/lib/youtube-dl-viewer; \
    cd /usr/local/lib/youtube-dl-viewer; \
    curl -fsSLO "$release/$name"; \
    curl -fsSL "$release/SHA2-256SUMS" | grep " $name\$" | sha256sum -c -; \
    mv "$name" yt-dlp; \
    chmod 755 yt-dlp; \
    ./yt-dlp --version

COPY --from=build /src/.build/release/YouTubeDLIndexServer /usr/local/bin/YouTubeDLIndexServer

ENV INDEX_CONFIG=/var/lib/youtube-dl-viewer/index-server.json \
    INDEX_DATA_ROOT=/var/lib/youtube-dl-viewer/data \
    INDEX_LISTEN_HOST=0.0.0.0 \
    INDEX_LISTEN_PORT=8765 \
    INDEX_YTDLP=/usr/local/lib/youtube-dl-viewer/yt-dlp

VOLUME /var/lib/youtube-dl-viewer
EXPOSE 8765

ENTRYPOINT ["YouTubeDLIndexServer"]
