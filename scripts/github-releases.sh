#!/bin/bash

# GitHub Releases Management Script
# Provides commands to list, get latest, and download GitHub release assets

set -euo pipefail

# Colors for output
readonly RED='\033[0;31m'
readonly GREEN='\033[0;32m'
readonly YELLOW='\033[1;33m'
readonly BLUE='\033[0;34m'
readonly NC='\033[0m' # No Color

# Default values
GITHUB_API_BASE="https://api.github.com"
DEFAULT_OUTPUT_DIR="./downloads"
GITHUB_TOKEN="${GITHUB_TOKEN:-}"
VERBOSE=false

# Usage information
usage() {
    cat << EOF
Usage: $0 <command> [options] <repository>

Commands:
    versions    List all releases for a repository
    latest      Get the latest release version
    assets      List assets and download links for a specific release
    download    Download assets for a specific version/release

Options:
    -t, --token TOKEN       GitHub token for authentication
    -o, --output DIR        Output directory for downloads (default: $DEFAULT_OUTPUT_DIR)
    -f, --filter PATTERN    Wildcard pattern to filter assets (can be used multiple times)
    -v, --verbose          Enable verbose output
    -p, --prerelease       Include pre-releases (for versions command)
    -h, --help             Show this help message

Arguments:
    repository             GitHub repository in format: owner/repo

Examples:
    $0 versions microsoft/vscode
    $0 latest microsoft/vscode
    $0 assets --version v1.85.0 microsoft/vscode
    $0 assets --latest microsoft/vscode
    $0 assets --latest --filter "*.deb" --filter "*arm64*" owner/repo
    $0 download --version v1.85.0 microsoft/vscode
    $0 download --latest microsoft/vscode
    $0 download --latest --filter "*.deb" aptakube/aptakube
    $0 download --latest --filter "*.tar.gz" microsoft/vscode
    $0 download --latest --filter "*.deb" --filter "*arm64*" owner/repo

EOF
}

# Logging functions
log_info() {
    echo -e "${BLUE}[INFO]${NC} $1" >&2
}

log_success() {
    echo -e "${GREEN}[SUCCESS]${NC} $1" >&2
}

log_warning() {
    echo -e "${YELLOW}[WARNING]${NC} $1" >&2
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $1" >&2
}

log_verbose() {
    if [[ "$VERBOSE" == "true" ]]; then
        echo -e "${BLUE}[DEBUG]${NC} $1" >&2
    fi
}

# Check if required commands are available
check_dependencies() {
    local missing_deps=()
    
    for cmd in curl jq; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            missing_deps+=("$cmd")
        fi
    done
    
    if [[ ${#missing_deps[@]} -gt 0 ]]; then
        log_error "Missing required dependencies: ${missing_deps[*]}"
        log_error "Please install them and try again."
        exit 1
    fi
}

# Make authenticated GitHub API request
github_api_request() {
    local url="$1"
    local headers=()
    
    if [[ -n "$GITHUB_TOKEN" ]]; then
        headers+=("-H" "Authorization: token $GITHUB_TOKEN")
    fi
    
    headers+=("-H" "Accept: application/vnd.github.v3+json")
    headers+=("-H" "User-Agent: github-releases-script")
    
    log_verbose "Making API request to: $url"
    
    local response
    if ! response=$(curl -s -w "HTTPSTATUS:%{http_code}" "${headers[@]}" "$url"); then
        log_error "Failed to make API request"
        return 1
    fi
    
    local http_code
    http_code=$(echo "$response" | sed -n 's/.*HTTPSTATUS:\([0-9]*\)$/\1/p')
    local body
    body=$(echo "$response" | sed 's/HTTPSTATUS:[0-9]*$//')
    
    log_verbose "HTTP Status: $http_code"
    
    case "$http_code" in
        200|201)
            echo "$body"
            return 0
            ;;
        401)
            log_error "Authentication failed. Please check your GitHub token."
            return 1
            ;;
        403)
            log_error "Access forbidden or rate limit exceeded."
            if [[ -z "$GITHUB_TOKEN" ]]; then
                log_error "Consider using a GitHub token with -t option for higher rate limits."
            fi
            return 1
            ;;
        404)
            log_error "Repository not found or not accessible."
            return 1
            ;;
        *)
            log_error "API request failed with status $http_code"
            log_verbose "Response: $body"
            return 1
            ;;
    esac
}

# List all releases
cmd_versions() {
    local repository="$1"
    local include_prerelease="${2:-false}"
    
    log_info "Fetching releases for $repository..."
    
    local releases
    if ! releases=$(github_api_request "$GITHUB_API_BASE/repos/$repository/releases"); then
        return 1
    fi
    
    if [[ "$include_prerelease" == "true" ]]; then
        echo "$releases" | jq -r '.[] | "\(.tag_name)\t\(.name // .tag_name)\t\(.published_at)\t\(if .prerelease then "prerelease" else "release" end)"'
    else
        echo "$releases" | jq -r '.[] | select(.prerelease == false) | "\(.tag_name)\t\(.name // .tag_name)\t\(.published_at)\trelease"'
    fi | while IFS=$'\t' read -r tag name published type; do
        printf "%-20s %-40s %-20s %s\n" "$tag" "$name" "${published%T*}" "$type"
    done
}

# Get latest release
cmd_latest() {
    local repository="$1"
    
    log_info "Fetching latest release for $repository..."
    
    local release
    if ! release=$(github_api_request "$GITHUB_API_BASE/repos/$repository/releases/latest"); then
        return 1
    fi
    
    local tag_name
    tag_name=$(echo "$release" | jq -r '.tag_name')
    
    if [[ "$tag_name" == "null" ]]; then
        log_error "No releases found for repository $repository"
        return 1
    fi
    
    echo "$tag_name"
}

# List assets for a specific release
cmd_assets() {
    local repository="$1"
    local version="$2"
    shift 2
    local filter_patterns=("$@")
    
    log_info "Fetching assets for $repository version $version..."
    
    local releases
    if ! releases=$(github_api_request "$GITHUB_API_BASE/repos/$repository/releases"); then
        return 1
    fi
    
    local release
    if [[ "$version" == "latest" ]]; then
        release=$(echo "$releases" | jq -r '.[0] | select(.prerelease == false)')
    else
        release=$(echo "$releases" | jq -r --arg version "$version" '.[] | select(.tag_name == $version)')
    fi
    
    if [[ -z "$release" || "$release" == "null" ]]; then
        log_error "Release $version not found for repository $repository"
        return 1
    fi
    
    local tag_name
    tag_name=$(echo "$release" | jq -r '.tag_name')
    
    local assets
    assets=$(echo "$release" | jq -r '.assets[]')
    
    if [[ -z "$assets" ]]; then
        log_warning "No assets found for release $tag_name"
        return 0
    fi
    
    if [[ ${#filter_patterns[@]} -gt 0 ]]; then
        log_success "Assets for release $tag_name (filtered by: ${filter_patterns[*]}):"
    else
        log_success "Assets for release $tag_name:"
    fi
    
    echo
    printf "%-40s %-15s %s\n" "Asset Name" "Size" "Download URL"
    printf "%-40s %-15s %s\n" "$(printf '%*s' 40 '' | tr ' ' '-')" "$(printf '%*s' 15 '' | tr ' ' '-')" "$(printf '%*s' 50 '' | tr ' ' '-')"
    
    local filtered_count=0
    local shown_count=0
    
    # Get assets into a temporary file to avoid subshell issues with counters
    local temp_assets
    temp_assets=$(mktemp)
    echo "$release" | jq -r '.assets[] | "\(.name)\t\(.size)\t\(.browser_download_url)"' > "$temp_assets"
    
    while IFS=$'\t' read -r name size url; do
        # Skip empty lines
        [[ -z "$name" ]] && continue
        
        # Apply filters if specified
        if [[ ${#filter_patterns[@]} -gt 0 ]]; then
            local matches_filter=false
            for pattern in "${filter_patterns[@]}"; do
                if [[ "$name" == $pattern ]]; then
                    matches_filter=true
                    break
                fi
            done
            
            if [[ "$matches_filter" == "false" ]]; then
                filtered_count=$((filtered_count + 1))
                continue
            fi
        fi
        
        local formatted_size
        formatted_size=$(numfmt --to=iec-i --suffix=B "$size" 2>/dev/null || echo "$size bytes")
        printf "%-40s %-15s %s\n" "$name" "$formatted_size" "$url"
        shown_count=$((shown_count + 1))
    done < "$temp_assets"
    
    rm -f "$temp_assets"
    
    # Show filtering summary
    if [[ ${#filter_patterns[@]} -gt 0 ]]; then
        echo
        log_info "Showing $shown_count assets (filtered out $filtered_count by patterns: ${filter_patterns[*]})"
    fi
}

# Download assets for a specific release
cmd_download() {
    local repository="$1"
    local version="$2"
    local output_dir="${3:-$DEFAULT_OUTPUT_DIR}"
    shift 3
    local filter_patterns=("$@")
    
    # Create output directory
    mkdir -p "$output_dir"
    
    log_info "Fetching release information for $repository version $version..."
    
    local releases
    if ! releases=$(github_api_request "$GITHUB_API_BASE/repos/$repository/releases"); then
        return 1
    fi
    
    local release
    if [[ "$version" == "latest" ]]; then
        release=$(echo "$releases" | jq -r '.[0] | select(.prerelease == false)')
    else
        release=$(echo "$releases" | jq -r --arg version "$version" '.[] | select(.tag_name == $version)')
    fi
    
    if [[ -z "$release" || "$release" == "null" ]]; then
        log_error "Release $version not found for repository $repository"
        return 1
    fi
    
    local tag_name
    tag_name=$(echo "$release" | jq -r '.tag_name')
    
    if [[ ${#filter_patterns[@]} -gt 0 ]]; then
        log_info "Downloading assets for release $tag_name (filters: ${filter_patterns[*]})..."
    else
        log_info "Downloading assets for release $tag_name..."
    fi
    
    # Create version-specific directory
    local version_dir="$output_dir/$repository/$tag_name"
    mkdir -p "$version_dir"
    
    # Get all assets info into a temporary file to avoid subshell issues
    local temp_assets
    temp_assets=$(mktemp)
    echo "$release" | jq -r '.assets[] | "\(.name)\t\(.browser_download_url)\t\(.size)"' > "$temp_assets"
    
    if [[ ! -s "$temp_assets" ]]; then
        log_warning "No assets found for release $tag_name"
        rm -f "$temp_assets"
        return 0
    fi
    
    log_verbose "Temporary assets file contains:"
    if [[ "$VERBOSE" == "true" ]]; then
        cat "$temp_assets" >&2
    fi
    
    local downloaded_count=0
    local skipped_count=0
    local failed_count=0
    local filtered_count=0
    local total_count=0
    
    # Count total assets for progress tracking
    total_count=$(wc -l < "$temp_assets")
    
    while IFS=$'\t' read -r name url size; do
        log_verbose "Processing asset: name='$name'"
        
        # Skip empty lines
        [[ -z "$name" ]] && continue
        
        # Apply filters if specified
        if [[ ${#filter_patterns[@]} -gt 0 ]]; then
            local matches_filter=false
            for pattern in "${filter_patterns[@]}"; do
                if [[ "$name" == $pattern ]]; then
                    matches_filter=true
                    log_verbose "Asset $name matches filter: $pattern"
                    break
                fi
            done
            
            if [[ "$matches_filter" == "false" ]]; then
                log_verbose "Skipping $name (doesn't match any filter: ${filter_patterns[*]})"
                filtered_count=$((filtered_count + 1))
                continue
            fi
        fi
        
        local file_path="$version_dir/$name"
        
        if [[ -f "$file_path" ]]; then
            log_info "Skipping $name (already exists)"
            skipped_count=$((skipped_count + 1))
            continue
        fi
        
        local formatted_size
        formatted_size=$(numfmt --to=iec-i --suffix=B "$size" 2>/dev/null || echo "$size bytes")
        log_info "Downloading $name ($formatted_size)..."
        
        local headers=()
        if [[ -n "$GITHUB_TOKEN" ]]; then
            headers+=("-H" "Authorization: token $GITHUB_TOKEN")
        fi
        
        if curl -s -L "${headers[@]}" -o "$file_path" "$url"; then
            log_success "Downloaded $name"
            downloaded_count=$((downloaded_count + 1))
        else
            log_error "Failed to download $name"
            rm -f "$file_path"
            failed_count=$((failed_count + 1))
        fi
    done < "$temp_assets"
    
    rm -f "$temp_assets"
    
    # Summary
    log_success "Download completed. Files saved to: $version_dir"
    log_info "Summary: $downloaded_count downloaded, $skipped_count skipped (already exist), $failed_count failed"
    if [[ ${#filter_patterns[@]} -gt 0 ]]; then
        log_info "Filters applied: $filtered_count assets filtered out by patterns '${filter_patterns[*]}'"
    fi
    
    # Return success if at least one file was processed successfully (downloaded or skipped)
    if [[ $((downloaded_count + skipped_count)) -gt 0 ]]; then
        return 0
    elif [[ "$filtered_count" -gt 0 ]] && [[ "$failed_count" -eq 0 ]]; then
        # All files were filtered out but no failures - this is ok
        log_info "No assets matched the filter patterns, but operation completed successfully"
        return 0
    else
        # No files processed and some failures occurred
        return 1
    fi
}

# Parse command line arguments
parse_args() {
    local command=""
    local repository=""
    local version=""
    local output_dir="$DEFAULT_OUTPUT_DIR"
    local include_prerelease=false
    local use_latest=false
    local filter_patterns=()
    
    while [[ $# -gt 0 ]]; do
        case $1 in
            versions|latest|assets|download)
                command="$1"
                shift
                ;;
            -t|--token)
                GITHUB_TOKEN="$2"
                shift 2
                ;;
            -o|--output)
                output_dir="$2"
                shift 2
                ;;
            -f|--filter)
                filter_patterns+=("$2")
                shift 2
                ;;
            -v|--verbose)
                VERBOSE=true
                shift
                ;;
            -p|--prerelease)
                include_prerelease=true
                shift
                ;;
            --version)
                version="$2"
                shift 2
                ;;
            --latest)
                use_latest=true
                shift
                ;;
            -h|--help)
                usage
                exit 0
                ;;
            -*)
                log_error "Unknown option: $1"
                usage
                exit 1
                ;;
            *)
                if [[ -z "$repository" ]]; then
                    repository="$1"
                else
                    log_error "Unexpected argument: $1"
                    usage
                    exit 1
                fi
                shift
                ;;
        esac
    done
    
    # Validate required arguments
    if [[ -z "$command" ]]; then
        log_error "Command is required"
        usage
        exit 1
    fi
    
    if [[ -z "$repository" ]]; then
        log_error "Repository is required"
        usage
        exit 1
    fi
    
    # Validate repository format
    if [[ ! "$repository" =~ ^[^/]+/[^/]+$ ]]; then
        log_error "Repository must be in format: owner/repo"
        exit 1
    fi
    
    # Execute command
    case "$command" in
        versions)
            cmd_versions "$repository" "$include_prerelease"
            ;;
        latest)
            cmd_latest "$repository"
            ;;
        assets)
            if [[ "$use_latest" == "true" ]]; then
                version="latest"
            elif [[ -z "$version" ]]; then
                log_error "Assets command requires --version or --latest option"
                usage
                exit 1
            fi
            cmd_assets "$repository" "$version" "${filter_patterns[@]}"
            ;;
        download)
            if [[ "$use_latest" == "true" ]]; then
                version="latest"
            elif [[ -z "$version" ]]; then
                log_error "Download command requires --version or --latest option"
                usage
                exit 1
            fi
            cmd_download "$repository" "$version" "$output_dir" "${filter_patterns[@]}"
            ;;
        *)
            log_error "Unknown command: $command"
            usage
            exit 1
            ;;
    esac
}

# Main function
main() {
    check_dependencies
    
    if [[ $# -eq 0 ]]; then
        usage
        exit 1
    fi
    
    parse_args "$@"
}

# Run main function if script is executed directly
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi