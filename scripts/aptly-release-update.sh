#!/bin/bash

# Aptly Release Update Script
# Easy command to update an existing publication/release from repositories
# Handles the full workflow: snapshot creation -> publication update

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
VERBOSE=false
DRY_RUN=false
FORCE_OVERWRITE=false
SIGNING=false
PASSPHRASE=""

# Script directory for finding other aptly scripts
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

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
Usage: $0 [options] <publication-prefix>

This script provides an easy way to refresh an existing publication/release.
It regenerates the package indices and metadata without changing sources or snapshots.

Arguments:
    publication-prefix     The publication prefix/endpoint to refresh (e.g., ubuntu/focal)

Options:
    -a, --api-base URL     Aptly server base URL (or set APTLY_API_BASE env var)
    -t, --token TOKEN      Aptly API token (optional, for authenticated instances)
    -v, --verbose          Enable verbose output
    -n, --dry-run          Show what would be done without actually doing it
    --force-overwrite      Force overwrite existing files during refresh
    --signing              Enable package signing
    --passphrase PHRASE    GPG passphrase for signing
    -h, --help             Show this help message

Examples:
    # Refresh production release (regenerate indices)
    $0 -a http://localhost:8080 production/focal

    # Refresh with signing enabled
    $0 -a http://localhost:8080 --signing --passphrase "secret" production/jammy

    # Refresh with force overwrite
    $0 -a http://localhost:8080 --force-overwrite ubuntu/focal

    # Dry run to see what would happen
    $0 --dry-run -v -a http://localhost:8080 testing/focal

Environment Variables:
    APTLY_API_BASE         Aptly server base URL (/api path added automatically)
    APTLY_TOKEN            Aptly API authentication token (optional)

Workflow:
    1. Refresh the existing publication (regenerate package indices and metadata)
    2. Maintain existing sources and snapshots unchanged
    3. Update Release, Packages, and other repository metadata files

EOF
}

# Parse command line arguments
parse_arguments() {
    if [[ $# -eq 0 ]]; then
        usage
        exit 1
    fi

    PUBLICATION_PREFIX=""

    while [[ $# -gt 0 ]]; do
        case $1 in
            -a|--api-base)
                APTLY_API_BASE="$2"
                shift 2
                ;;
            -t|--token)
                APTLY_TOKEN="$2"
                shift 2
                ;;
            -v|--verbose)
                VERBOSE=true
                shift
                ;;
            -n|--dry-run)
                DRY_RUN=true
                shift
                ;;
            --force-overwrite)
                FORCE_OVERWRITE=true
                shift
                ;;
            --signing)
                SIGNING=true
                shift
                ;;
            --passphrase)
                PASSPHRASE="$2"
                shift 2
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
                if [[ -z "$PUBLICATION_PREFIX" ]]; then
                    PUBLICATION_PREFIX="$1"
                else
                    log_error "Only one publication prefix is allowed"
                    usage
                    exit 1
                fi
                shift
                ;;
        esac
    done

    # Validate required arguments
    if [[ -z "$PUBLICATION_PREFIX" ]]; then
        log_error "Publication prefix is required"
        usage
        exit 1
    fi
}

# Validate configuration
validate_config() {
    if [[ -z "$APTLY_API_BASE" ]]; then
        log_error "Aptly API base URL is required. Use -a option or set APTLY_API_BASE environment variable."
        exit 1
    fi

    # Normalize API base URL (remove trailing slash and add /api if not present)
    APTLY_API_BASE="${APTLY_API_BASE%/}"
    if [[ ! "$APTLY_API_BASE" =~ /api$ ]]; then
        APTLY_API_BASE="${APTLY_API_BASE}/api"
    fi
}

# Make API request with proper error handling
api_request() {
    local method="$1"
    local endpoint="$2"
    local data="${3:-}"
    
    local url="${APTLY_API_BASE}${endpoint}"
    local curl_args=(
        -s
        -X "$method"
        -H "Content-Type: application/json"
        -w "%{http_code}"
    )
    
    # Add authorization header only if token is provided
    if [[ -n "$APTLY_TOKEN" ]]; then
        curl_args+=(-H "Authorization: Bearer $APTLY_TOKEN")
    fi
    
    if [[ -n "$data" ]]; then
        curl_args+=(-d "$data")
    fi
    
    log_debug "API Request: $method $url"
    if [[ -n "$data" ]]; then
        log_debug "Request Data: $data"
    fi
    
    if [[ "$DRY_RUN" == "true" && "$method" != "GET" ]]; then
        log_info "[DRY RUN] Would make API request: $method $endpoint"
        echo '200'
        return 0
    fi
    
    local response
    response=$(curl "${curl_args[@]}" "$url")
    
    local http_code="${response: -3}"
    local body="${response%???}"
    
    log_debug "HTTP Status: $http_code"
    log_debug "Response Body: $body"
    
    if [[ "$http_code" -ge 200 && "$http_code" -lt 300 ]]; then
        echo "$body"
        return 0
    else
        log_error "API request failed with status $http_code: $body"
        return 1
    fi
}

# Refresh publication (regenerate indices)
refresh_publication() {
    local publication_prefix="$1"
    
    log_info "Refreshing publication '$publication_prefix'"
    log_info "This will regenerate package indices and metadata without changing sources"
    
    # URL encode the prefix
    local encoded_prefix
    encoded_prefix=$(printf '%s' "$publication_prefix" | jq -sRr @uri)
    
    # Build the request data for publication update
    local data="{}"
    
    # Add force overwrite if requested
    if [[ "$FORCE_OVERWRITE" == "true" ]]; then
        data=$(echo "$data" | jq '.ForceOverwrite = true')
    fi
    
    # Add signing configuration
    if [[ "$SIGNING" == "true" ]]; then
        if [[ -n "$PASSPHRASE" ]]; then
            data=$(echo "$data" | jq --arg passphrase "$PASSPHRASE" '.Signing = {Skip: false, Passphrase: $passphrase}')
        else
            data=$(echo "$data" | jq '.Signing = {Skip: false}')
        fi
    else
        data=$(echo "$data" | jq '.Signing = {Skip: true}')
    fi
    
    log_debug "Refresh data: $data"
    
    # Make the API call to refresh the publication
    local response
    response=$(api_request "PUT" "/publish/$encoded_prefix" "$data")
    
    if [[ $? -eq 0 ]]; then
        log_success "Successfully refreshed publication: $publication_prefix"
        log_info "Package indices and metadata have been regenerated"
        return 0
    else
        log_error "Failed to refresh publication: $publication_prefix"
        return 1
    fi
}

# Main workflow function
main() {
    parse_arguments "$@"
    validate_config
    
    log_info "Starting Aptly publication refresh"
    log_info "Publication: $PUBLICATION_PREFIX"
    
    if [[ "$DRY_RUN" == "true" ]]; then
        log_warning "DRY RUN MODE - No actual changes will be made"
    fi
    
    # Refresh the publication (regenerate indices)
    if refresh_publication "$PUBLICATION_PREFIX"; then
        log_success "Publication refresh completed successfully!"
        log_info "Package indices and metadata have been regenerated for: $PUBLICATION_PREFIX"
    else
        log_error "Failed to refresh publication: $PUBLICATION_PREFIX"
        exit 1
    fi
}

# Check if script is being sourced or executed
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi