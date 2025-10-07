#!/bin/bash

# GitHub to Aptly Automation Script
# Orchestrates the complete workflow: GitHub releases -> Download -> Upload -> Refresh publications
# Checks for new versions, downloads matching assets, uploads to Aptly, and refreshes publications

set -euo pipefail

# Colors for output
readonly RED='\033[0;31m'
readonly GREEN='\033[0;32m'
readonly YELLOW='\033[1;33m'
readonly BLUE='\033[0;34m'
readonly NC='\033[0m' # No Color

# Default values
APTLY_API_BASE="${APTLY_API_BASE:-}"
APTLY_TOKEN="${APTLY_TOKEN:-}"
GITHUB_TOKEN="${GITHUB_TOKEN:-}"
VERBOSE=false
DRY_RUN=false
FORCE_REPLACE=false
STATE_FILE="./github-aptly-state.json"
DOWNLOAD_DIR="./downloads"
CLEANUP_DOWNLOADS=true
PARALLEL_JOBS=3
CONFIG_FILE=""

# Script directory for finding other scripts
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Configuration storage (will be populated from config file)
declare -A REPO_CONFIG=()
declare -a PUBLICATIONS=()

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

log_debug() {
    if [[ "$VERBOSE" == "true" ]]; then
        echo -e "${BLUE}[DEBUG]${NC} $1" >&2
    fi
}

# Usage information
usage() {
    cat << EOF
Usage: $0 [options] CONFIG_FILE

This script automates the complete workflow from GitHub releases to Aptly publications:
1. Checks for new releases in specified GitHub repositories
2. Downloads matching assets using filters
3. Uploads .deb files to Aptly repositories  
4. Refreshes specified publications

Arguments:
    CONFIG_FILE            JSON configuration file specifying repositories to track

Configuration File Format:
    {
        "aptly_api_base": "http://localhost:8080",
        "github_token": "ghp_xxxxxxxxxxxx",
        "publications": ["pub1", "pub2"],
        "repositories": {
            "owner/repo": {
                "filters": ["*.deb", "*linux*"],
                "repos": ["debian/trixie", "ubuntu/focal"]
            }
        }
    }

Options:
    --state-file FILE      State file to track processed versions (default: $STATE_FILE)
    --download-dir DIR     Download directory (default: $DOWNLOAD_DIR)
    --keep-downloads       Don't clean up downloaded files after processing
    --parallel-jobs N      Number of parallel download jobs (default: $PARALLEL_JOBS)

API Options:
    -a, --aptly-api URL    Aptly server base URL (or set APTLY_API_BASE env var)
    -t, --aptly-token TOKEN Aptly API token (optional, for authenticated instances)
    -g, --github-token TOKEN GitHub token (or set GITHUB_TOKEN env var)

Control Options:
    -v, --verbose          Enable verbose output
    -f, --force-replace    Force replace existing packages in repositories
    -n, --dry-run          Show what would be done without actually doing it
    -h, --help             Show this help message

Examples:
    # Basic usage with config file
    $0 config.json -a http://localhost:8080

    # With environment variables and verbose output
    export APTLY_API_BASE="http://localhost:8080"
    export GITHUB_TOKEN="ghp_xxxxxxxxxxxx"
    $0 config.json --verbose

    # Dry run to see what would be processed
    $0 config.json --dry-run --verbose -a http://localhost:8080

Environment Variables:
    APTLY_API_BASE         Aptly server base URL
    APTLY_TOKEN            Aptly API authentication token (optional)
    GITHUB_TOKEN           GitHub API token for higher rate limits and private repos

State Management:
    The script maintains a state file to track which versions have been processed
    for each repository, preventing duplicate downloads and uploads.

EOF
}

# Parse command line arguments
parse_arguments() {
    while [[ $# -gt 0 ]]; do
        case $1 in
            --state-file)
                STATE_FILE="$2"
                shift 2
                ;;
            --download-dir)
                DOWNLOAD_DIR="$2"
                shift 2
                ;;
            --keep-downloads)
                CLEANUP_DOWNLOADS=false
                shift
                ;;
            --parallel-jobs)
                PARALLEL_JOBS="$2"
                if ! [[ "$PARALLEL_JOBS" =~ ^[0-9]+$ ]] || [[ "$PARALLEL_JOBS" -lt 1 ]]; then
                    log_error "Parallel jobs must be a positive integer"
                    exit 1
                fi
                shift 2
                ;;
            -a|--aptly-api)
                APTLY_API_BASE="$2"
                shift 2
                ;;
            -t|--aptly-token)
                APTLY_TOKEN="$2"
                shift 2
                ;;
            -g|--github-token)
                GITHUB_TOKEN="$2"
                shift 2
                ;;
            -v|--verbose)
                VERBOSE=true
                shift
                ;;
            -f|--force-replace)
                FORCE_REPLACE=true
                shift
                ;;
            -n|--dry-run)
                DRY_RUN=true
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
                # First non-option argument should be the config file
                if [[ -z "$CONFIG_FILE" ]]; then
                    CONFIG_FILE="$1"
                else
                    log_error "Unexpected argument: $1"
                    usage
                    exit 1
                fi
                shift
                ;;
        esac
    done
}

# Load and validate configuration from JSON file
load_config() {
    if [[ -z "$CONFIG_FILE" ]]; then
        log_error "Configuration file must be specified"
        usage
        exit 1
    fi

    if [[ ! -f "$CONFIG_FILE" ]]; then
        log_error "Configuration file not found: $CONFIG_FILE"
        exit 1
    fi

    log_info "Loading configuration from $CONFIG_FILE"
    
    # Validate JSON syntax
    if ! jq empty "$CONFIG_FILE" 2>/dev/null; then
        log_error "Invalid JSON in configuration file: $CONFIG_FILE"
        exit 1
    fi

    # Load aptly API base URL from config (can be overridden by environment or command line)
    if [[ -z "$APTLY_API_BASE" ]] && jq -e '.aptly_api_base' "$CONFIG_FILE" >/dev/null 2>&1; then
        APTLY_API_BASE=$(jq -r '.aptly_api_base' "$CONFIG_FILE")
        log_debug "Loaded Aptly API base from config: $APTLY_API_BASE"
    fi

    # Load GitHub token from config (can be overridden by environment or command line)
    if [[ -z "$GITHUB_TOKEN" ]] && jq -e '.github_token' "$CONFIG_FILE" >/dev/null 2>&1; then
        GITHUB_TOKEN=$(jq -r '.github_token' "$CONFIG_FILE")
        log_debug "Loaded GitHub token from config (${#GITHUB_TOKEN} characters)"
    fi

    # Load publications (optional)
    if jq -e '.publications' "$CONFIG_FILE" >/dev/null 2>&1; then
        while IFS= read -r pub; do
            PUBLICATIONS+=("$pub")
        done < <(jq -r '.publications[]?' "$CONFIG_FILE")
    fi

    # Load repository configurations
    if ! jq -e '.repositories' "$CONFIG_FILE" >/dev/null 2>&1; then
        log_error "Configuration file must contain 'repositories' section"
        exit 1
    fi

    # Parse each repository configuration
    while IFS= read -r repo; do
        log_debug "Loading config for repository: $repo"
        
        # Get filters for this repo
        local filters=()
        while IFS= read -r filter; do
            filters+=("$filter")
        done < <(jq -r --arg repo "$repo" '.repositories[$repo].filters[]?' "$CONFIG_FILE")

        # Get aptly repos for this repo (required)
        local aptly_repos=()
        if jq -e --arg repo "$repo" '.repositories[$repo].repos' "$CONFIG_FILE" >/dev/null 2>&1; then
            while IFS= read -r aptly_repo; do
                aptly_repos+=("$aptly_repo")
            done < <(jq -r --arg repo "$repo" '.repositories[$repo].repos[]?' "$CONFIG_FILE")
        fi

        if [[ ${#filters[@]} -eq 0 ]]; then
            log_error "Repository $repo must have at least one filter specified"
            exit 1
        fi

        if [[ ${#aptly_repos[@]} -eq 0 ]]; then
            log_error "Repository $repo must have 'repos' array specified with at least one Aptly repository"
            exit 1
        fi

        # Store config in associative array (JSON format for easy parsing later)
        REPO_CONFIG["$repo"]=$(jq -n --argjson filters "$(printf '%s\n' "${filters[@]}" | jq -R . | jq -s .)" \
                                   --argjson repos "$(printf '%s\n' "${aptly_repos[@]}" | jq -R . | jq -s .)" \
                                   '{filters: $filters, repos: $repos}')
        
        log_debug "Configured $repo: filters=${filters[*]}, aptly_repos=${aptly_repos[*]}"
    done < <(jq -r '.repositories | keys[]' "$CONFIG_FILE")

    if [[ ${#REPO_CONFIG[@]} -eq 0 ]]; then
        log_error "No repositories configured"
        exit 1
    fi
}

# Validate configuration
validate_config() {
    if [[ -z "$APTLY_API_BASE" ]]; then
        log_error "Aptly API base URL is required. Specify in config file, use -a option, or set APTLY_API_BASE environment variable."
        exit 1
    fi

    # Check if required scripts exist
    local required_scripts=("github-releases.sh" "aptly-uploader.sh" "aptly-publisher.sh")
    for script in "${required_scripts[@]}"; do
        if [[ ! -x "$SCRIPT_DIR/$script" ]]; then
            log_error "Required script not found or not executable: $SCRIPT_DIR/$script"
            exit 1
        fi
    done

    # Create download directory if it doesn't exist
    if [[ ! -d "$DOWNLOAD_DIR" ]]; then
        mkdir -p "$DOWNLOAD_DIR"
    fi
}

# Initialize or load state file
load_state() {
    if [[ -f "$STATE_FILE" ]]; then
        log_info "Loading existing state from: $STATE_FILE"
        if ! jq empty "$STATE_FILE" 2>/dev/null; then
            log_warning "State file is corrupted, starting fresh"
            echo '{}' > "$STATE_FILE"
        else
            # Show loaded state
            local state_count
            state_count=$(jq 'length' "$STATE_FILE")
            log_info "Loaded state for $state_count repositories"
            
            if [[ "$VERBOSE" == "true" ]]; then
                log_debug "Current tracked versions:"
                jq -r 'to_entries[] | "  \(.key): \(.value)"' "$STATE_FILE"
            fi
        fi
    else
        log_info "Creating new state file: $STATE_FILE"
        echo '{}' > "$STATE_FILE"
    fi
}

# Save state to file
save_state() {
    local repo="$1"
    local version="$2"
    
    log_info "Saving processed state: $repo -> $version"
    
    if [[ "$DRY_RUN" == "true" ]]; then
        log_info "[DRY RUN] Would save state: $repo -> $version to $STATE_FILE"
        return 0
    fi
    
    # Ensure state file exists and is valid JSON
    if [[ ! -f "$STATE_FILE" ]]; then
        echo '{}' > "$STATE_FILE"
    fi
    
    local temp_file
    temp_file=$(mktemp)
    
    if jq --arg repo "$repo" --arg version "$version" \
        '.[$repo] = $version' "$STATE_FILE" > "$temp_file"; then
        mv "$temp_file" "$STATE_FILE"
        log_success "State saved: $repo version $version recorded in $STATE_FILE"
        
        # Show current state for verification
        if [[ "$VERBOSE" == "true" ]]; then
            log_debug "Current state file contents:"
            jq . "$STATE_FILE" | while IFS= read -r line; do
                log_debug "  $line"
            done
        fi
    else
        log_error "Failed to update state file: $STATE_FILE"
        rm -f "$temp_file"
        return 1
    fi
}

# Get last processed version for a repository
get_last_version() {
    local repo="$1"
    
    jq -r --arg repo "$repo" '.[$repo] // ""' "$STATE_FILE"
}

# Get latest release version from GitHub
get_latest_version() {
    local repo="$1"
    
    log_debug "Getting latest version for: $repo"
    
    local cmd_args=("latest")
    
    if [[ -n "$GITHUB_TOKEN" ]]; then
        cmd_args+=(--token "$GITHUB_TOKEN")
    fi
    
    if [[ "$VERBOSE" == "true" ]]; then
        cmd_args+=(--verbose)
    fi
    
    cmd_args+=("$repo")
    
    log_debug "Running: $SCRIPT_DIR/github-releases.sh ${cmd_args[*]}"
    
    local version
    version=$("$SCRIPT_DIR/github-releases.sh" "${cmd_args[@]}" 2>/dev/null | head -n1)
    
    echo "$version"
}

# Download assets for a repository and version
download_assets() {
    local repo="$1"
    local version="$2"
    local filters=("${@:3}")
    
    log_info "Downloading assets for $repo version $version"
    
    local repo_download_dir="$DOWNLOAD_DIR/$repo/$version"
    mkdir -p "$repo_download_dir"
    
    local success=true
    
    # Build command args for download with all filters
    local cmd_args=("download")
    cmd_args+=(--version "$version")
    cmd_args+=(--output "$repo_download_dir")
    
    # Add all filters to the command
    for filter in "${filters[@]}"; do
        cmd_args+=(--filter "$filter")
    done
    
    if [[ -n "$GITHUB_TOKEN" ]]; then
        cmd_args+=(--token "$GITHUB_TOKEN")
    fi
    
    if [[ "$VERBOSE" == "true" ]]; then
        cmd_args+=(--verbose)
    fi
    
    cmd_args+=("$repo")
    
    log_debug "Running: $SCRIPT_DIR/github-releases.sh ${cmd_args[*]}"
    
    if [[ "$DRY_RUN" == "true" ]]; then
        log_info "[DRY RUN] Would download: $repo $version with filters ${filters[*]}"
    else
        if ! "$SCRIPT_DIR/github-releases.sh" "${cmd_args[@]}"; then
            log_error "Failed to download assets for $repo $version with filters ${filters[*]}"
            success=false
        fi
    fi
    
    if [[ "$success" == "true" ]]; then
        echo "$repo_download_dir"
        return 0
    else
        return 1
    fi
}

# Upload .deb files to Aptly repositories
upload_to_aptly() {
    local download_dir="$1"
    local aptly_repos=("${@:2}")
    
    # Find .deb files in the download directory
    local deb_files=()
    if [[ -d "$download_dir" ]]; then
        while IFS= read -r -d '' file; do
            deb_files+=("$file")
        done < <(find "$download_dir" -type f -name "*.deb" -print0)
    fi
    
    if [[ ${#deb_files[@]} -eq 0 ]]; then
        log_warning "No .deb files found in: $download_dir"
        return 0
    fi
    
    log_info "Found ${#deb_files[@]} .deb files to upload"
    
    # Upload to all repositories in a single call to enable proper noRemove handling
    log_info "Uploading to Aptly repositories: ${aptly_repos[*]}"
    
    local cmd_args=(-a "$APTLY_API_BASE")
    
    if [[ -n "$APTLY_TOKEN" ]]; then
        cmd_args+=(--token "$APTLY_TOKEN")
    fi
    
    if [[ "$VERBOSE" == "true" ]]; then
        cmd_args+=(--verbose)
    fi
    
    if [[ "$DRY_RUN" == "true" ]]; then
        cmd_args+=(--dry-run)
    fi
    
    if [[ "$FORCE_REPLACE" == "true" ]]; then
        cmd_args+=(--force-replace)
    fi
    
    # Add all repositories
    for aptly_repo in "${aptly_repos[@]}"; do
        cmd_args+=(--repo "$aptly_repo")
    done
    
    cmd_args+=("$download_dir")
    
    log_debug "Running: $SCRIPT_DIR/aptly-uploader.sh ${cmd_args[*]}"
    
    local success=true
    if ! "$SCRIPT_DIR/aptly-uploader.sh" "${cmd_args[@]}"; then
        log_error "Failed to upload to Aptly repositories: ${aptly_repos[*]}"
        success=false
    fi
    
    if [[ "$success" == "true" ]]; then
        log_success "Successfully uploaded to all Aptly repositories"
        return 0
    else
        return 1
    fi
}

# Refresh publications
refresh_publications() {
    local publications=("${@}")
    
    log_info "Refreshing ${#publications[@]} publications"
    
    local success=true
    
    for publication in "${publications[@]}"; do
        log_info "Refreshing publication: $publication"
        
        local cmd_args=("refresh" "$publication")
        cmd_args+=(-a "$APTLY_API_BASE")
        
        if [[ -n "$APTLY_TOKEN" ]]; then
            cmd_args+=(--token "$APTLY_TOKEN")
        fi
        
        if [[ "$VERBOSE" == "true" ]]; then
            cmd_args+=(--verbose)
        fi
        
        if [[ "$DRY_RUN" == "true" ]]; then
            cmd_args+=(--dry-run)
        fi
        
        log_debug "Running: $SCRIPT_DIR/aptly-publisher.sh ${cmd_args[*]}"
        
        if ! "$SCRIPT_DIR/aptly-publisher.sh" "${cmd_args[@]}"; then
            log_error "Failed to refresh publication: $publication"
            success=false
        fi
    done
    
    if [[ "$success" == "true" ]]; then
        log_success "Successfully refreshed all publications"
        return 0
    else
        return 1
    fi
}

# Clean up download directory
cleanup_downloads() {
    if [[ "$CLEANUP_DOWNLOADS" == "true" && -d "$DOWNLOAD_DIR" ]]; then
        log_info "Cleaning up downloads directory: $DOWNLOAD_DIR"
        
        if [[ "$DRY_RUN" == "true" ]]; then
            log_info "[DRY RUN] Would remove: $DOWNLOAD_DIR"
        else
            rm -rf "$DOWNLOAD_DIR"
        fi
    fi
}

# Process a single GitHub repository
process_repository() {
    local repo="$1"
    
    log_info "Processing repository: $repo"
    
    # Get configuration for this repository
    local repo_config="${REPO_CONFIG[$repo]}"
    if [[ -z "$repo_config" ]]; then
        log_error "No configuration found for repository: $repo"
        return 1
    fi
    
    # Parse filters and aptly repos from config
    local filters=()
    local aptly_repos=()
    
    while IFS= read -r filter; do
        filters+=("$filter")
    done < <(echo "$repo_config" | jq -r '.filters[]')
    
    while IFS= read -r aptly_repo; do
        aptly_repos+=("$aptly_repo")
    done < <(echo "$repo_config" | jq -r '.repos[]')
    
    log_debug "Repository $repo filters: ${filters[*]}"
    log_debug "Repository $repo aptly repos: ${aptly_repos[*]}"
    
    # Get latest version
    local latest_version
    latest_version=$(get_latest_version "$repo")
    
    if [[ -z "$latest_version" ]]; then
        log_error "Could not get latest version for: $repo"
        return 1
    fi
    
    log_info "Latest version for $repo: $latest_version"
    
    # Check if already processed
    local last_processed
    last_processed=$(get_last_version "$repo")
    
    if [[ -n "$last_processed" && "$last_processed" == "$latest_version" ]]; then
        log_info "Version $latest_version already processed for $repo, skipping"
        return 2
    fi
    
    log_info "New version detected: $last_processed -> $latest_version"
    
    # Download assets with repository-specific filters
    local download_dir
    if download_dir=$(download_assets "$repo" "$latest_version" "${filters[@]}"); then
        log_success "Downloaded assets for $repo $latest_version"
        
        # Upload to repository-specific Aptly repos
        if upload_to_aptly "$download_dir" "${aptly_repos[@]}"; then
            log_success "Uploaded $repo $latest_version to Aptly"
            
            # Save state - this records the successful processing
            if save_state "$repo" "$latest_version"; then
                log_success "Successfully processed and recorded: $repo $latest_version"
            else
                log_error "Uploaded successfully but failed to save state for $repo $latest_version"
                return 1
            fi
            
            return 0
        else
            log_error "Failed to upload $repo $latest_version to Aptly"
            return 1
        fi
    else
        log_error "Failed to download assets for $repo $latest_version"
        return 1
    fi
}

# Main function
main() {
    parse_arguments "$@"
    load_config
    validate_config
    load_state
    
    log_info "Starting GitHub to Aptly automation"
    log_info "Configuration file: $CONFIG_FILE"
    log_info "GitHub repositories: ${!REPO_CONFIG[*]}"
    log_info "Aptly API base: $APTLY_API_BASE"
    log_info "Publications: ${PUBLICATIONS[*]}"
    
    if [[ "$DRY_RUN" == "true" ]]; then
        log_warning "DRY RUN MODE - No actual changes will be made"
    fi
    
    # Process each GitHub repository
    local processed_any=false
    local failed_repos=()
    
    for repo in "${!REPO_CONFIG[@]}"; do
        local exit_code=0
        process_repository "$repo" || exit_code=$?
        
        if [[ $exit_code -eq 0 ]]; then
            # Success - new version was processed and uploaded
            processed_any=true
        elif [[ $exit_code -eq 2 ]]; then
            # Success but skipped - no new version (don't set processed_any)
            log_debug "Repository $repo was skipped (no new version)"
        else
            # Failure
            failed_repos+=("$repo")
        fi
    done
    
    # Report failures
    if [[ ${#failed_repos[@]} -gt 0 ]]; then
        log_error "Failed to process repositories: ${failed_repos[*]}"
    fi
    
    # Refresh publications if any repositories were processed successfully
    if [[ "$processed_any" == "true" ]]; then
        log_info "New packages were uploaded, refreshing publications"
        
        if refresh_publications "${PUBLICATIONS[@]}"; then
            log_success "All publications refreshed successfully"
        else
            log_error "Some publications failed to refresh"
        fi
    else
        log_info "No new packages were processed, skipping publication refresh"
    fi
    
    # Cleanup
    cleanup_downloads
    
    # Final summary
    local total_repos=${#REPO_CONFIG[@]}
    local success_count=$((total_repos - ${#failed_repos[@]}))
    log_success "Automation completed: $success_count/$total_repos repositories processed successfully"
    
    # Show final state
    log_info "Final processed versions recorded in: $STATE_FILE"
    if [[ -f "$STATE_FILE" ]]; then
        log_info "Successfully processed versions:"
        jq -r 'to_entries[] | "  \(.key): \(.value)"' "$STATE_FILE" | while IFS= read -r line; do
            log_success "$line"
        done
    fi
    
    if [[ ${#failed_repos[@]} -gt 0 ]]; then
        exit 1
    fi
}

# Check if script is being sourced or executed
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi