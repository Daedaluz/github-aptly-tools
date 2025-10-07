# GitHub .deb Fetcher

A bash script that automatically downloads all `.deb` artifacts from GitHub project releases.

## Features

- Downloads all `.deb` files from GitHub releases
- Supports both public and private repositories (with token)
- Organizes downloads by release version
- Handles rate limiting and API errors gracefully
- Supports filtering by latest release or including prereleases
- Colorized output with progress tracking
- Skip already downloaded files
- Version tracking to avoid re-downloading same releases
- Comprehensive error handling and logging

## Requirements

- `bash` (4.0+)
- `curl`
- `jq` (JSON processor)
- `ca-certificates` (for HTTPS)

## Usage

### Basic Usage

```bash
# Download all .deb files from a public repository
./entrypoint.sh owner/repository

# Download only from the latest release
./entrypoint.sh --latest owner/repository

# Include pre-releases
./entrypoint.sh --prerelease owner/repository

# Specify custom output directory
./entrypoint.sh -o /path/to/downloads owner/repository

# Use GitHub token for private repos or higher rate limits
./entrypoint.sh -t ghp_xxxxxxxxxxxx owner/repository

# Enable verbose output
./entrypoint.sh --verbose owner/repository
```

### Command Line Options

- `-o, --output DIR`: Output directory (default: `./downloads`)
- `-t, --token TOKEN`: GitHub API token
- `-l, --latest`: Download only from the latest release
- `-p, --prerelease`: Include pre-releases
- `-f, --force`: Force download even if version hasn't changed
- `-v, --verbose`: Enable verbose output
- `-h, --help`: Show help message

### Environment Variables

- `GITHUB_TOKEN`: GitHub API token (alternative to `--token` option)

## Examples

```bash
# Download VS Code .deb files
./entrypoint.sh microsoft/vscode

# Download from private repo with token
export GITHUB_TOKEN="ghp_xxxxxxxxxxxx"
./entrypoint.sh private-owner/private-repo

# Download only latest release to specific directory
./entrypoint.sh --latest --output /tmp/debs microsoft/vscode

# Download including prereleases with verbose output
./entrypoint.sh --prerelease --verbose owner/repo

# Force download even if version hasn't changed
./entrypoint.sh --latest --force owner/repo
```

## Docker Usage

The project includes a Dockerfile for containerized usage:

```bash
# Build the container
docker build -t github-deb-fetcher .

# Run the container
docker run --rm -v $(pwd)/downloads:/downloads github-deb-fetcher owner/repository

# With environment variable for token
docker run --rm -e GITHUB_TOKEN=ghp_xxx -v $(pwd)/downloads:/downloads github-deb-fetcher owner/repository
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
├── latest/
│   └── package_latest_amd64.deb
└── .last_version_owner_repo  # Version tracking file

## Version Tracking

When using the `--latest` option, the script automatically tracks the last downloaded version to avoid unnecessary re-downloads:

- **Automatic Skip**: If the latest version from the API matches the last downloaded version, the script will skip downloading and exit successfully
- **Version File**: A `.last_version_<owner>_<repo>` file is created in the output directory to store the version information
- **Force Override**: Use the `--force` flag to bypass version checking and force a re-download

Example workflow:
```bash
# First run - downloads v1.2.3
./entrypoint.sh --latest owner/repo

# Second run - skips download (no new version)
./entrypoint.sh --latest owner/repo
# Output: "Already have the latest version (v1.2.3)"

# Force re-download if needed
./entrypoint.sh --latest --force owner/repo
```

**Note**: Version tracking only works with the `--latest` flag. When downloading all releases, version tracking is disabled.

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