FROM rust:1-alpine AS build
WORKDIR /src
COPY Cargo.toml Cargo.lock ./
COPY src ./src
# Cache mounts keep crates and compiled deps between builds (much faster rebuilds).
RUN --mount=type=cache,target=/usr/local/cargo/registry \
    --mount=type=cache,target=/src/target \
    cargo build --release --locked && cp target/release/flaky /flaky

FROM alpine:3
COPY --from=build /flaky /usr/local/bin/flaky
USER 65532
EXPOSE 8080
ENTRYPOINT ["/usr/local/bin/flaky"]
