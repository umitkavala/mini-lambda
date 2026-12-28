FROM --platform=$BUILDPLATFORM golang:1.27.5@sha256:3e9fdd830830e9c6005d172aefd8a14aa1fd193c9975c6cb244b7810173f6d1a AS build
ARG TARGETARCH
ARG COMMIT
ARG BUILD_TIME
WORKDIR /src
COPY go.mod ./
COPY cmd ./cmd
COPY internal ./internal
RUN CGO_ENABLED=0 GOARCH=$TARGETARCH go build -trimpath \
    -ldflags "-X main.commit=$COMMIT -X main.buildTime=$BUILD_TIME" \
    -o /minilambda ./cmd/minilambda

FROM gcr.io/distroless/static-debian13:nonroot@sha256:8ce6dd87e9823c5b48dcfb2c8604714ccb351ce59607327bcc4957448da279b5
# deploy.sh cleans up old images by this label.
LABEL org.opencontainers.image.title=mini-lambda
COPY --from=build /minilambda /minilambda
ENTRYPOINT ["/minilambda"]
