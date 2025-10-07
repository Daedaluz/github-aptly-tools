FROM debian:trixie-slim

# Install required packages
RUN apt update && apt upgrade -y && apt install -y \
    curl \
    ca-certificates \
    jq \
    && rm -rf /var/lib/apt/lists/*

# Create app directory
WORKDIR /app

# Copy the scripts
COPY scripts/ /app/scripts/

# Make scripts executable
RUN chmod +x /app/scripts/*.sh

# Create downloads directory
VOLUME ["/downloads"]

# Set default output directory to the volume
ENV DEFAULT_OUTPUT_DIR="/downloads"

# Set the entrypoint
ENTRYPOINT ["/app/scripts/github-releases.sh"]
