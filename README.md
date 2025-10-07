# GitHub Aptly Tools

A comprehensive collection of bash scripts for automating GitHub release downloads and Aptly repository management. This toolkit provides end-to-end automation for maintaining Debian/Ubuntu package repositories with packages sourced from GitHub releases.

## Tools Overview

### 🔄 `github-releases.sh`
Downloads `.deb` files from GitHub releases with intelligent version tracking and filtering.

### 📦 `aptly-uploader.sh` 
Uploads `.deb` packages to Aptly repositories via REST API with deduplication and error handling.

### 🚀 `aptly-publisher.sh`
Manages Aptly publication snapshots and updates with GPG signing support.

### 🔧 `aptly-repo-manager.sh`
Creates and manages Aptly repositories with automatic configuration.

### 🤖 `github-aptly-automation.sh`
Complete end-to-end automation orchestrating all tools for hands-off repository management.

## Requirements

- `bash` (4.0+)
- `curl`
- `jq` (JSON processor)  
- `ca-certificates` (for HTTPS)
- Access to Aptly API server (for Aptly tools)

## Quick Start

### 1. GitHub Release Downloader

```bash
# Download all .deb files from a repository
./scripts/github-releases.sh microsoft/vscode

# Download only latest release
./scripts/github-releases.sh --latest --token $GITHUB_TOKEN microsoft/vscode

# Download with filtering
./scripts/github-releases.sh --latest --output ./downloads --verbose microsoft/vscode
```

### 2. Aptly Package Upload

```bash
# Upload packages to multiple repositories
./scripts/aptly-uploader.sh -a https://aptly-api.example.com/api \
  --repo ubuntu-jammy --repo debian-bookworm \
  ./downloads/*.deb

# Force replace existing packages
./scripts/aptly-uploader.sh --force-replace -a https://aptly-api.example.com/api \
  --repo ubuntu-jammy ./downloads/*.deb
```

### 3. Complete Automation

```bash
# Set up configuration file (see config.example.json)
cp config.example.json config.json

# Run full automation
./scripts/github-aptly-automation.sh config.json
```

## Detailed Tool Documentation

### github-releases.sh

Downloads `.deb` files from GitHub releases with smart version tracking.

**Usage:**
```bash
./scripts/github-releases.sh [OPTIONS] OWNER/REPO

Options:
  -o, --output DIR     Output directory (default: ./downloads)
  -t, --token TOKEN    GitHub API token
  -l, --latest         Download only latest release
  -p, --prerelease     Include pre-releases  
  -f, --force          Force download even if version unchanged
  -v, --verbose        Enable verbose output
  -h, --help          Show help message
```

**Examples:**
```bash
# Download all releases
./scripts/github-releases.sh microsoft/vscode

# Latest only with token
./scripts/github-releases.sh --latest --token $GITHUB_TOKEN microsoft/vscode

# Custom output directory
./scripts/github-releases.sh -o /tmp/packages --latest derailed/k9s
```

### aptly-uploader.sh

Uploads `.deb` packages to Aptly repositories via REST API.

**Usage:**
```bash
./scripts/aptly-uploader.sh -a API_URL [OPTIONS] FILES...

Options:
  -a, --api URL           Aptly API base URL (required)
  -r, --repo NAME         Target repository name (can be used multiple times)
  -f, --force-replace     Force overwrite existing packages
  -d, --dry-run          Show what would be uploaded without doing it
  -v, --verbose          Enable verbose output
  -h, --help            Show help message
```

**Examples:**
```bash
# Upload to single repository
./scripts/aptly-uploader.sh -a https://aptly.example.com/api -r ubuntu-jammy *.deb

# Upload to multiple repositories with force replace
./scripts/aptly-uploader.sh -a https://aptly.example.com/api \
  --force-replace -r ubuntu-jammy -r debian-bookworm *.deb

# Dry run to test configuration
./scripts/aptly-uploader.sh -a https://aptly.example.com/api -r ubuntu-jammy --dry-run *.deb
```

### aptly-publisher.sh

Manages Aptly publication snapshots and updates.

**Usage:**
```bash  
./scripts/aptly-publisher.sh -a API_URL [OPTIONS] PUBLICATION...

Options:
  -a, --api URL      Aptly API base URL (required)
  -v, --verbose     Enable verbose output
  -h, --help        Show help message
```

**Examples:**
```bash
# Refresh publications
./scripts/aptly-publisher.sh -a https://aptly.example.com/api ubuntu/jammy debian/bookworm

# Verbose output
./scripts/aptly-publisher.sh -a https://aptly.example.com/api --verbose ubuntu/jammy
```

### github-aptly-automation.sh

Complete end-to-end automation combining all tools.

**Usage:**
```bash
./scripts/github-aptly-automation.sh [OPTIONS] CONFIG_FILE

Options:
  -v, --verbose     Enable verbose output
  -f, --force       Force re-download and re-upload all packages
  -h, --help        Show help message
```

**Configuration File (JSON):**
```json
{
  "github_token": "ghp_xxxxxxxxxxxx",
  "aptly_api_base": "https://aptly.example.com/api",
  "publications": ["ubuntu/jammy", "debian/bookworm"],
  "repositories": {
    "microsoft/vscode": {
      "filters": ["*.deb"],
      "aptly_repos": ["ubuntu-jammy", "debian-bookworm"]
    },
    "derailed/k9s": {
      "filters": ["*amd64*.deb", "*arm64*.deb"],  
      "aptly_repos": ["ubuntu-jammy", "debian-bookworm"]
    }
  }
}
```

## Docker Usage

Run any of the tools in a containerized environment:

```bash
# Build the container
docker build -t github-aptly-tools .

# Run github-releases.sh
docker run --rm -v $(pwd)/downloads:/downloads github-aptly-tools \
  /app/scripts/github-releases.sh --latest microsoft/vscode

# Run full automation
docker run --rm -v $(pwd)/downloads:/downloads -v $(pwd)/config.json:/app/config.json \
  github-aptly-tools /app/scripts/github-aptly-automation.sh /app/config.json

# Interactive mode
docker run --rm -it -v $(pwd):/workspace github-aptly-tools bash
```

## Output Structure

Downloads are organized by release tag:

```
downloads/
├── v1.0.0/
│   ├── package_1.0.0_amd64.deb
│   └── package_1.0.0_arm64.deb
├── v1.1.0/
│   ├── package_1.1.0_amd64.deb
│   └── package_1.1.0_arm64.deb
└── .last_version_owner_repo  # Version tracking file
```

## Automation Features

- **Version Tracking**: Automatically skips processing if no new versions available
- **Error Handling**: Continues processing other repositories even if one fails  
- **Deduplication**: Avoids uploading duplicate packages unless forced
- **Publication Optimization**: Only refreshes publications when new packages are uploaded
- **Comprehensive Logging**: Detailed logs for debugging and monitoring

## API Rate Limits
```

## API Rate Limits

- **Unauthenticated requests**: 60 requests per hour
- **Authenticated requests**: 5,000 requests per hour

For repositories with many releases, consider using a GitHub token to avoid rate limiting.

## Error Handling

The script handles various error conditions:

- Invalid repository format
- API rate limiting
- Network connectivity issues
- Missing or invalid GitHub tokens
- File download failures
- JSON parsing errors

## Contributing

Feel free to submit issues and enhancement requests!

## License

This project is open source and available under the MIT License.