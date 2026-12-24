# Build with the repository root as context: docker build -f server/Dockerfile .
FROM ubuntu:24.04 AS build
RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential ca-certificates cmake libssl-dev libcurl4-openssl-dev libsqlite3-dev python3 python3-cryptography openssl
WORKDIR /src
COPY lib/opus/opus lib/opus/opus
COPY server server
RUN cmake -S server -B build -DCMAKE_BUILD_TYPE=Release \
 && cmake --build build --parallel 2 \
 && ctest --test-dir build --output-on-failure \
 && bash server/deploy/package.sh build/server /image

FROM scratch
COPY --from=build /image/rootfs/ /
USER 1000:1000
ENTRYPOINT ["/server"]
