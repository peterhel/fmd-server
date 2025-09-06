#!/bin/bash

# Exit immediately if a command exits with a non-zero status.
set -ex

# --- Configuration ---
AWS_ACCOUNT_ID="148128991342"
AWS_REGION="eu-north-1"
ECR_REPO_NAME="fmd"
IMAGE_TAG="latest"
LAMBDA_DOCKERFILE="lambda.Dockerfile"
BUILDER_NAME="mybuilder"
AWS_PROFILE="generic"

# Check the architecture of your Mac to determine the target platform.
MAC_ARCH=$(uname -m)
if [ "$MAC_ARCH" = "arm64" ]; then
  TARGET_PLATFORM="linux/arm64"
  GO_ARCH="arm64"
  WEB_ADAPTER_SUFFIX="-aarch64"
else
  TARGET_PLATFORM="linux/amd64"
  GO_ARCH="amd64"
  WEB_ADAPTER_SUFFIX=""
fi

echo "Building for target platform: $TARGET_PLATFORM"

# --- Step 1: Modify the Dockerfile for the Correct Architecture ---
cat > temp.lambda.Dockerfile <<EOF
FROM golang:1.24-bookworm AS builder
WORKDIR /go/src/fmd-server
ENV GOPATH=/go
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
RUN GOOS=linux GOARCH=$GO_ARCH CGO_ENABLED=0 go build -o /tmp/fmd main.go

FROM debian:bookworm-slim
RUN apt update && \
    apt install --no-install-recommends -y ca-certificates && \
    rm -rf /var/lib/apt/lists/*

# Install AWS Lambda Web Adapter as an external extension (arch-aware)
COPY --from=public.ecr.aws/awsguru/aws-lambda-adapter:0.9.1$WEB_ADAPTER_SUFFIX /lambda-adapter /opt/extensions/lambda-adapter

# Ensure app listens on the port the adapter expects
ENV PORT=8080

# App user
RUN useradd --no-create-home --uid 1000 fmd-server

# App binary
COPY --from=builder /tmp/fmd /opt/fmd-server
RUN chown fmd-server:fmd-server /opt/fmd-server && \
    chmod 0550 /opt/fmd-server

# Prepare EFS mount path (harmless if EFS mounts over it)
RUN mkdir -p /mnt/fmd-server /mnt/fmd-server/db

USER fmd-server
EXPOSE 8080/tcp
EXPOSE 8443/tcp

# Ensure DB dir exists at cold start and run the server on EFS
ENTRYPOINT ["/bin/sh","-c","mkdir -p /mnt/fmd-server/db && exec /opt/fmd-server serve --db-dir /mnt/fmd-server/db"]
EOF

# --- Step 2: Set up Docker Buildx ---
# Check if the builder exists, create it if it doesn't.
if ! docker buildx inspect "$BUILDER_NAME" &>/dev/null; then
  echo "Creating Docker Buildx builder: $BUILDER_NAME"
  docker buildx create --name "$BUILDER_NAME" --use
else
  echo "Using existing Docker Buildx builder: $BUILDER_NAME"
  docker buildx use "$BUILDER_NAME"
fi

# Ensure the builder is running and ready.
docker buildx inspect --bootstrap

# --- Step 3: Build and Push the Image ---
echo "Building and pushing Docker image to ECR..."
FULL_ECR_URI="$AWS_ACCOUNT_ID.dkr.ecr.$AWS_REGION.amazonaws.com/$ECR_REPO_NAME:$IMAGE_TAG"

# Authenticate Docker with ECR.
aws ecr get-login-password --region "$AWS_REGION" | docker login --username AWS --password-stdin "$AWS_ACCOUNT_ID.dkr.ecr.$AWS_REGION.amazonaws.com"

# Use buildx to build the image and push it in a single command.
docker buildx build --platform "$TARGET_PLATFORM" -t "$FULL_ECR_URI" -f temp.lambda.Dockerfile . --push

# --- Step 4: Clean Up ---
echo "Cleaning up temporary Dockerfile and builder instance."
rm temp.lambda.Dockerfile
# You can optionally remove the builder after you're done.
# docker buildx rm "$BUILDER_NAME"

echo "Done! The image has been pushed to ECR: $FULL_ECR_URI"