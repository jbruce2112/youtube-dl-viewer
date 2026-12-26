# Index server for Ubuntu. The build stage has the Swift toolchain.
# The runtime stage keeps the Swift libraries the binary needs for HTTPS, and ffmpeg for thumbnail frames.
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

COPY --from=build /src/.build/release/YouTubeDLIndexServer /usr/local/bin/YouTubeDLIndexServer

ENV INDEX_CONFIG=/var/lib/youtube-dl-viewer/index-server.json \
    INDEX_DATA_ROOT=/var/lib/youtube-dl-viewer/data \
    INDEX_LISTEN_HOST=0.0.0.0 \
    INDEX_LISTEN_PORT=8765

VOLUME /var/lib/youtube-dl-viewer
EXPOSE 8765

ENTRYPOINT ["YouTubeDLIndexServer"]
