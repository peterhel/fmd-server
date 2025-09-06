# (Your original builder stage remains the same)
FROM golang:1.24-bookworm AS builder
WORKDIR /go/src/fmd-server
ENV GOPATH=/go
# pre-download and only redownload in subsequent builds if they change
COPY go.mod go.sum ./
RUN go mod download && go mod verify
COPY go.mod .
COPY go.sum .
COPY main.go .
COPY cmd/ cmd/
COPY backend/ backend/
COPY user/ user/
COPY utils/ utils/
COPY web/ web/
RUN go build -o /tmp/fmd main.go

# (Your original final stage, with modifications)
FROM debian:bookworm-slim
RUN apt update && \
    apt install --no-install-recommends -y ca-certificates && \
    rm -rf /var/lib/apt/lists/*

# Add the AWS Lambda Web Adapter as an extension
# You'll need to specify the correct version and architecture here.
# Check the public.ecr.aws/awsguru/aws-lambda-adapter repository for the latest version.
COPY --from=public.ecr.aws/awsguru/aws-lambda-adapter:0.9.1 /lambda-adapter /opt/extensions/lambda-adapter

# Create user
RUN useradd --no-create-home --uid 1000 fmd-server
# Copy files and configure permissions
ARG BIN_FILE=/opt/fmd-server
ARG DB_DIR=/var/lib/fmd-server/db
COPY --from=builder /tmp/fmd "$BIN_FILE"
RUN chown fmd-server:fmd-server "$BIN_FILE" && \
    chmod 0550 "$BIN_FILE"
RUN mkdir -p "$DB_DIR"
RUN chown -R fmd-server:fmd-server "$DB_DIR" && \
    chmod -R 0660 "$DB_DIR" && \
    chmod 0770 "$DB_DIR"
# Change to user
USER fmd-server

EXPOSE 8080/tcp
EXPOSE 8443/tcp

# Set the entry point to your application, with the web adapter handling the communication.
# The web adapter will automatically run your application and manage the Lambda lifecycle.
ENTRYPOINT ["/opt/fmd-server", "serve", "--db-dir", "/var/lib/fmd-server/db"]