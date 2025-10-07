#!/bin/bash

# Aptly Debian Package Upload and Repository Management Script
# Recursively finds .deb files, uploads them to Aptly API, 
# assigns them to repositories, and cleans up afterward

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
REPOSITORIES=()
SEARCH_DIR=""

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
Usage: $0 [options] <directory>

This script recursively finds .deb files in a directory, uploads them to Aptly API,
assigns them to specified repositories, and then cleans up the files.

Options:
    -a, --api-base URL      Aptly server base URL (or set APTLY_API_BASE env var, /api path added automatically)
    -t, --token TOKEN       Aptly API token (optional, for authenticated instances)
    -r, --repo REPO         Repository name to add packages to (can be used multiple times)
    -v, --verbose          Enable verbose output
    -n, --dry-run          Show what would be done without actually doing it
    -h, --help             Show this help message

Arguments:
    directory              Directory to recursively search for .deb files

Examples:
    $0 -a https://apt.example.com -t mytoken -r repo1 -r repo2 ./downloads
    $0 -a http://localhost:8080 --verbose --repo main-repo /var/cache/apt/archives
    $0 --dry-run --repo testing ./build-output

Environment Variables:
    APTLY_API_BASE         Aptly server base URL (/api path added automatically)
    APTLY_TOKEN            Aptly API authentication token (optional)

EOF
}

# Parse command line arguments
parse_arguments() {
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
            -r|--repo)
                REPOSITORIES+=("$2")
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
                if [[ -z "$SEARCH_DIR" ]]; then
                    SEARCH_DIR="$1"
                else
                    log_error "Multiple directories specified. Only one directory is allowed."
                    exit 1
                fi
                shift
                ;;
        esac
    done
}

# Validate configuration
validate_config() {
    if [[ -z "$APTLY_API_BASE" ]]; then
        log_error "Aptly API base URL is required. Use -a option or set APTLY_API_BASE environment variable."
        exit 1
    fi

    if [[ -z "$SEARCH_DIR" ]]; then
        log_error "Directory to search is required."
        usage
        exit 1
    fi

    if [[ ! -d "$SEARCH_DIR" ]]; then
        log_error "Directory does not exist: $SEARCH_DIR"
        exit 1
    fi

    if [[ ${#REPOSITORIES[@]} -eq 0 ]]; then
        log_error "At least one repository must be specified with -r option."
        exit 1
    fi

    # Normalize API base URL (remove trailing slash and add /api if not present)
    APTLY_API_BASE="${APTLY_API_BASE%/}"
    if [[ ! "$APTLY_API_BASE" =~ /api$ ]]; then
        APTLY_API_BASE="${APTLY_API_BASE}/api"
    fi
}

# Find all .deb files in the directory
find_deb_files() {
    local search_dir="$1"
    log_info "Searching for .deb files in: $search_dir"
    
    # Use find to recursively locate all .deb files
    local deb_files=()
    while IFS= read -r -d '' file; do
        deb_files+=("$file")
    done < <(find "$search_dir" -type f -name "*.deb" -print0)
    
    log_info "Found ${#deb_files[@]} .deb files"
    
    if [[ "$VERBOSE" == "true" ]]; then
        for file in "${deb_files[@]}"; do
            log_debug "Found: $file"
        done
    fi
    
    printf '%s\n' "${deb_files[@]}"
}

# Make API request with proper error handling
api_request() {
    local method="$1"
    local endpoint="$2"
    local data="${3:-}"
    local content_type="${4:-application/json}"
    
    local url="${APTLY_API_BASE}${endpoint}"
    local curl_args=(
        -s
        -X "$method"
        -H "Content-Type: $content_type"
        -w "%{http_code}"
    )
    
    # Add authorization header only if token is provided
    if [[ -n "$APTLY_TOKEN" ]]; then
        curl_args+=(-H "Authorization: Bearer $APTLY_TOKEN")
    fi
    
    if [[ -n "$data" ]]; then
        if [[ "$content_type" == "application/json" ]]; then
            curl_args+=(-d "$data")
        else
            curl_args+=(-F "$data")
        fi
    fi
    
    log_debug "API Request: $method $url"
    
    if [[ "$DRY_RUN" == "true" ]]; then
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

# Upload a .deb file to Aptly
upload_deb_file() {
    local file_path="$1"
    local filename
    filename=$(basename "$file_path")
    
    log_info "Uploading: $filename"
    
    if [[ "$DRY_RUN" == "true" ]]; then
        log_info "[DRY RUN] Would upload: $file_path"
        echo '{"package_id": "dry-run-package-id", "name": "'"$filename"'"}'
        return 0
    fi
    
    # Upload file using multipart form data
    local response
    response=$(api_request "POST" "/packages" "file=@$file_path" "multipart/form-data")
    
    if [[ $? -eq 0 ]]; then
        log_success "Uploaded: $filename"
        echo "$response"
    else
        log_error "Failed to upload: $filename"
        return 1
    fi
}

# Add package to repositories
add_to_repositories() {
    local package_id="$1"
    local package_name="$2"
    
    for repo in "${REPOSITORIES[@]}"; do
        log_info "Adding $package_name to repository: $repo"
        
        local data
        data=$(printf '{"package_id": "%s", "repository": "%s"}' "$package_id" "$repo")
        
        local response
        response=$(api_request "POST" "/repositories/$repo/packages" "$data")
        
        if [[ $? -eq 0 ]]; then
            log_success "Added $package_name to repository: $repo"
        else
            log_error "Failed to add $package_name to repository: $repo"
            return 1
        fi
    done
}

# Delete package from Aptly API
delete_package_from_api() {
    local package_id="$1"
    local package_name="$2"
    
    log_info "Deleting package from API: $package_name"
    
    local response
    response=$(api_request "DELETE" "/packages/$package_id")
    
    if [[ $? -eq 0 ]]; then
        log_success "Deleted package from API: $package_name"
    else
        log_error "Failed to delete package from API: $package_name"
        return 1
    fi
}

# Delete local file
delete_local_file() {
    local file_path="$1"
    local filename
    filename=$(basename "$file_path")
    
    log_info "Deleting local file: $filename"
    
    if [[ "$DRY_RUN" == "true" ]]; then
        log_info "[DRY RUN] Would delete: $file_path"
        return 0
    fi
    
    if rm "$file_path"; then
        log_success "Deleted local file: $filename"
    else
        log_error "Failed to delete local file: $filename"
        return 1
    fi
}

# Process a single .deb file
process_deb_file() {
    local file_path="$1"
    local filename
    filename=$(basename "$file_path")
    
    log_info "Processing: $filename"
    
    # Upload file
    local upload_response
    upload_response=$(upload_deb_file "$file_path")
    
    if [[ $? -ne 0 ]]; then
        log_error "Skipping $filename due to upload failure"
        return 1
    fi
    
    # Extract package ID from response
    local package_id
    if [[ "$DRY_RUN" == "true" ]]; then
        package_id="dry-run-package-id"
    else
        package_id=$(echo "$upload_response" | jq -r '.package_id // .id // empty')
        if [[ -z "$package_id" || "$package_id" == "null" ]]; then
            log_error "Could not extract package ID from upload response"
            return 1
        fi
    fi
    
    # Add to repositories
    if ! add_to_repositories "$package_id" "$filename"; then
        log_error "Failed to add to repositories, cleaning up..."
        delete_package_from_api "$package_id" "$filename"
        return 1
    fi
    
    # Clean up: delete from API and local file
    if ! delete_package_from_api "$package_id" "$filename"; then
        log_warning "Package added to repositories but failed to delete from API"
    fi
    
    if ! delete_local_file "$file_path"; then
        log_warning "Package processed but failed to delete local file"
        return 1
    fi
    
    log_success "Successfully processed: $filename"
}

# Main function
main() {
    parse_arguments "$@"
    validate_config
    
    log_info "Starting Aptly upload process"
    log_info "API Base: $APTLY_API_BASE"
    log_info "Search Directory: $SEARCH_DIR"
    log_info "Repositories: ${REPOSITORIES[*]}"
    
    if [[ "$DRY_RUN" == "true" ]]; then
        log_warning "DRY RUN MODE - No actual changes will be made"
    fi
    
    # Find all .deb files
    local deb_files
    mapfile -t deb_files < <(find_deb_files "$SEARCH_DIR")
    
    if [[ ${#deb_files[@]} -eq 0 ]]; then
        log_warning "No .deb files found in $SEARCH_DIR"
        exit 0
    fi
    
    # Process each file
    local success_count=0
    local failure_count=0
    
    for file in "${deb_files[@]}"; do
        if process_deb_file "$file"; then
            ((success_count++))
        else
            ((failure_count++))
        fi
    done
    
    log_info "Processing complete"
    log_success "Successfully processed: $success_count files"
    
    if [[ $failure_count -gt 0 ]]; then
        log_error "Failed to process: $failure_count files"
        exit 1
    fi
}

# Check if script is being sourced or executed
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi