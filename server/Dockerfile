FROM elixir:1.19 AS build

ENV MIX_ENV=prod
WORKDIR /app

RUN apt-get update && \
    apt-get install -y --no-install-recommends build-essential git && \
    rm -rf /var/lib/apt/lists/*

RUN mix local.hex --force && mix local.rebar --force

COPY mix.exs mix.lock ./
COPY config config
RUN mix deps.get --only ${MIX_ENV}
RUN mix deps.compile

COPY lib lib
COPY docs docs
COPY examples examples
COPY deploy deploy
COPY scripts scripts
RUN mix compile
RUN mix release

FROM debian:bookworm-slim AS app

RUN apt-get update && \
    apt-get install -y --no-install-recommends libstdc++6 openssl ca-certificates libncurses6 && \
    rm -rf /var/lib/apt/lists/*

ENV LANG=C.UTF-8 \
    HOME=/opt/saffron \
    RELEASE_DISTRIBUTION=name \
    RELEASE_NODE=saffron_server

WORKDIR /opt/saffron

COPY --from=build /app/_build/prod/rel/saffron_server ./

EXPOSE 5300/udp
EXPOSE 41010/tcp

CMD ["/opt/saffron/bin/saffron_server", "foreground"]
