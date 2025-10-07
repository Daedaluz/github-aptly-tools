#!/bin/bash

# Aptly Publication Management Script
# Manages Aptly publications including creating, updating, deleting publications
# and managing snapshots for consistent package distribution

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
COMMAND=""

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
Usage: $0 <command> [options] [arguments...]

This script manages Aptly publications for distributing package repositories.

Commands:
    list                   List all publications
    show <prefix>          Show details of a specific publication
    create                 Create a new publication from repository or snapshot
    update <prefix>        Update an existing publication with new snapshots
    refresh <prefix>       Refresh publication (regenerate indices without changing sources)
    delete <prefix>        Delete a publication
    snapshot               Manage snapshots (list, create, show, delete)

Create Options:
    --distribution DIST    Distribution name (e.g., focal, jammy)
    --component COMP       Component name (e.g., main, contrib) [default: main]
    --architectures ARCH   Architectures (comma-separated) [default: amd64]
    --source-kind KIND     Source type: 'repo' or 'snapshot' [default: repo]
    --sources SOURCES      Comma-separated list of repository or snapshot names
    --prefix PREFIX        Publication prefix/endpoint name
    --no-signing           Disable package signing (enabled by default)
    --passphrase PHRASE    GPG passphrase for signing

Update Options:
    --snapshots SNAPS      Comma-separated list of snapshots to switch to
    --force-overwrite      Force overwrite existing files

Snapshot Options:
    --name NAME            Snapshot name
    --repo REPO            Repository name to create snapshot from
    --description DESC     Snapshot description

Global Options:
    -a, --api-base URL     Aptly server base URL (or set APTLY_API_BASE env var, /api path added automatically)
    -t, --token TOKEN      Aptly API token (optional, for authenticated instances)
    -v, --verbose          Enable verbose output
    -n, --dry-run          Show what would be done without actually doing it
    -h, --help             Show this help message

Examples:
    # List all publications
    $0 list -a http://localhost:8080

    # Create publication from repository
    $0 create -a http://localhost:8080 \\
        --distribution focal --component main \\
        --sources myrepo --prefix ubuntu/focal

    # Create publication from snapshot
    $0 create -a http://localhost:8080 \\
        --distribution focal --source-kind snapshot \\
        --sources myrepo-20241007 --prefix ubuntu/focal

    # Update publication with new snapshot
    $0 update ubuntu/focal -a http://localhost:8080 \\
        --snapshots myrepo-20241008 --force-overwrite

    # Refresh publication (regenerate indices)
    $0 refresh ubuntu/focal -a http://localhost:8080

    # Create snapshot from repository
    $0 snapshot -a http://localhost:8080 \\
        --name myrepo-20241007 --repo myrepo \\
        --description "Snapshot of myrepo on 2024-10-07"

    # Show publication details
    $0 show ubuntu/focal -a http://localhost:8080

Environment Variables:
    APTLY_API_BASE         Aptly server base URL (/api path added automatically)
    APTLY_TOKEN            Aptly API authentication token (optional)

EOF
}

# Parse command line arguments
parse_arguments() {
    if [[ $# -eq 0 ]]; then
        usage
        exit 1
    fi

    # First argument should be the command
    COMMAND="$1"
    shift

    case "$COMMAND" in
        list|show|create|update|refresh|delete|snapshot)
            ;;
        *)
            log_error "Unknown command: $COMMAND"
            usage
            exit 1
            ;;
    esac

    # Command-specific variables
    PUBLICATION_PREFIX=""
    DISTRIBUTION=""
    COMPONENT="main"
    ARCHITECTURES="amd64"
    SOURCE_KIND="repo"
    SOURCES=""
    SIGNING=true
    PASSPHRASE=""
    SNAPSHOTS=""
    SNAPSHOT_NAME=""
    SNAPSHOT_REPO=""
    SNAPSHOT_DESCRIPTION=""

    while [[ $# -gt 0 ]]; do
        case $1 in
            --distribution)
                DISTRIBUTION="$2"
                shift 2
                ;;
            --component)
                COMPONENT="$2"
                shift 2
                ;;
            --architectures)
                ARCHITECTURES="$2"
                shift 2
                ;;
            --source-kind)
                SOURCE_KIND="$2"
                if [[ "$SOURCE_KIND" != "repo" && "$SOURCE_KIND" != "snapshot" ]]; then
                    log_error "Source kind must be 'repo' or 'snapshot'"
                    exit 1
                fi
                shift 2
                ;;
            --sources)
                SOURCES="$2"
                shift 2
                ;;
            --prefix)
                PUBLICATION_PREFIX="$2"
                shift 2
                ;;
            --no-signing)
                SIGNING=false
                shift
                ;;
            --passphrase)
                PASSPHRASE="$2"
                shift 2
                ;;
            --snapshots)
                SNAPSHOTS="$2"
                shift 2
                ;;
            --force-overwrite)
                FORCE_OVERWRITE=true
                shift
                ;;
            --name)
                SNAPSHOT_NAME="$2"
                shift 2
                ;;
            --repo)
                SNAPSHOT_REPO="$2"
                shift 2
                ;;
            --description)
                SNAPSHOT_DESCRIPTION="$2"
                shift 2
                ;;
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
                # Handle positional arguments based on command
                if [[ "$COMMAND" == "show" || "$COMMAND" == "update" || "$COMMAND" == "refresh" || "$COMMAND" == "delete" ]]; then
                    if [[ -z "$PUBLICATION_PREFIX" ]]; then
                        PUBLICATION_PREFIX="$1"
                    else
                        log_error "Multiple prefixes specified for $COMMAND command"
                        exit 1
                    fi
                else
                    log_error "Unexpected argument: $1"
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

# List all publications
list_publications() {
    log_info "Listing all publications"
    
    local response
    response=$(api_request "GET" "/publish")
    
    if [[ $? -ne 0 ]]; then
        return 1
    fi
    
    if [[ "$response" == "[]" ]]; then
        log_info "No publications found"
        return 0
    fi
    
    echo -e "${BLUE}Publications:${NC}"
    echo "============"
    
    echo "$response" | jq -r '.[] | "\(.Prefix // ".")/\(.Distribution) [\(.Component)] - \(.Architectures | join(","))"'
}

# Show publication details
show_publication() {
    local prefix="$1"
    
    log_info "Showing details for publication: $prefix"
    
    # URL encode the prefix
    local encoded_prefix
    encoded_prefix=$(printf '%s' "$prefix" | jq -sRr @uri)
    
    local response
    response=$(api_request "GET" "/publish/$encoded_prefix")
    
    if [[ $? -ne 0 ]]; then
        return 1
    fi
    
    echo -e "${BLUE}Publication Details: $prefix${NC}"
    echo "================================"
    echo "$response" | jq -r '
        "Distribution: " + .Distribution,
        "Component: " + .Component,
        "Architectures: " + (.Architectures | join(", ")),
        "Sources: " + (.Sources | map(.Name) | join(", ")),
        "Storage: " + (.Storage // "default"),
        "Prefix: " + (.Prefix // "."),
        "Created: " + (.CreatedAt // "unknown")'
}

# Create snapshot from repository
create_snapshot() {
    local name="$1"
    local repo="$2"
    local description="${3:-Snapshot of $repo}"
    
    log_info "Creating snapshot '$name' from repository '$repo'"
    
    local data
    data=$(jq -n \
        --arg name "$name" \
        --arg repo "$repo" \
        --arg desc "$description" \
        '{
            "Name": $name,
            "SourceSnapshots": [],
            "Description": $desc,
            "SourceKind": "local",
            "Sources": [$repo]
        }')
    
    local response
    response=$(api_request "POST" "/repos/$repo/snapshots" "$data")
    
    if [[ $? -eq 0 ]]; then
        log_success "Created snapshot: $name"
        return 0
    else
        log_error "Failed to create snapshot: $name"
        return 1
    fi
}

# List snapshots
list_snapshots() {
    log_info "Listing all snapshots"
    
    local response
    response=$(api_request "GET" "/snapshots")
    
    if [[ $? -ne 0 ]]; then
        return 1
    fi
    
    if [[ "$response" == "[]" ]]; then
        log_info "No snapshots found"
        return 0
    fi
    
    echo -e "${BLUE}Snapshots:${NC}"
    echo "=========="
    
    echo "$response" | jq -r '.[] | "\(.Name) - \(.Description // "No description")"'
}

# Show snapshot details
show_snapshot() {
    local name="$1"
    
    log_info "Showing details for snapshot: $name"
    
    local response
    response=$(api_request "GET" "/snapshots/$name")
    
    if [[ $? -ne 0 ]]; then
        return 1
    fi
    
    echo -e "${BLUE}Snapshot Details: $name${NC}"
    echo "=========================="
    echo "$response" | jq -r '
        "Name: " + .Name,
        "Description: " + (.Description // "No description"),
        "Created: " + (.CreatedAt // "unknown")'
}

# Delete snapshot
delete_snapshot() {
    local name="$1"
    
    log_info "Deleting snapshot: $name"
    
    local response
    response=$(api_request "DELETE" "/snapshots/$name")
    
    if [[ $? -eq 0 ]]; then
        log_success "Deleted snapshot: $name"
        return 0
    else
        log_error "Failed to delete snapshot: $name"
        return 1
    fi
}

# Create publication
create_publication() {
    # Validate required parameters
    if [[ -z "$DISTRIBUTION" ]]; then
        log_error "Distribution is required for creating publication"
        exit 1
    fi
    
    if [[ -z "$SOURCES" ]]; then
        log_error "Sources are required for creating publication"
        exit 1
    fi
    
    if [[ -z "$PUBLICATION_PREFIX" ]]; then
        log_error "Publication prefix is required"
        exit 1
    fi
    
    log_info "Creating publication: $PUBLICATION_PREFIX"
    log_info "Distribution: $DISTRIBUTION, Component: $COMPONENT"
    log_info "Architectures: $ARCHITECTURES"
    log_info "Source kind: $SOURCE_KIND, Sources: $SOURCES"
    
    # Convert comma-separated values to arrays
    IFS=',' read -ra arch_array <<< "$ARCHITECTURES"
    IFS=',' read -ra source_array <<< "$SOURCES"
    
    # Build the request data
    local source_refs=()
    for source in "${source_array[@]}"; do
        source_refs+=("{\"Name\": \"$source\", \"Component\": \"$COMPONENT\"}")
    done
    
    local sources_json
    sources_json=$(printf '%s\n' "${source_refs[@]}" | jq -s '.')
    
    local architectures_json
    architectures_json=$(printf '%s\n' "${arch_array[@]}" | jq -R . | jq -s '.')
    
    local data
    data=$(jq -n \
        --arg dist "$DISTRIBUTION" \
        --arg prefix "$PUBLICATION_PREFIX" \
        --argjson sources "$sources_json" \
        --argjson architectures "$architectures_json" \
        --arg source_kind "$SOURCE_KIND" \
        --argjson signing "$SIGNING" \
        '{
            "Distribution": $dist,
            "Prefix": $prefix,
            "Sources": $sources,
            "Architectures": $architectures,
            "SourceKind": $source_kind,
            "Signing": {
                "Skip": ($signing | not)
            }
        }')
    
    # Add passphrase if signing is enabled and passphrase provided
    if [[ "$SIGNING" == "true" && -n "$PASSPHRASE" ]]; then
        data=$(echo "$data" | jq --arg passphrase "$PASSPHRASE" '.Signing.Passphrase = $passphrase')
    fi
    
    local endpoint
    if [[ "$SOURCE_KIND" == "repo" ]]; then
        endpoint="/publish"
    else
        endpoint="/publish"
    fi
    
    local response
    response=$(api_request "POST" "$endpoint" "$data")
    
    if [[ $? -eq 0 ]]; then
        log_success "Created publication: $PUBLICATION_PREFIX"
        return 0
    else
        log_error "Failed to create publication: $PUBLICATION_PREFIX"
        return 1
    fi
}

# Update publication
update_publication() {
    local prefix="$1"
    
    if [[ -z "$SNAPSHOTS" ]]; then
        log_error "Snapshots are required for updating publication"
        exit 1
    fi
    
    log_info "Updating publication: $prefix"
    log_info "New snapshots: $SNAPSHOTS"
    
    # Convert comma-separated snapshots to array
    IFS=',' read -ra snapshot_array <<< "$SNAPSHOTS"
    
    # Build snapshots references
    local snapshot_refs=()
    for snapshot in "${snapshot_array[@]}"; do
        snapshot_refs+=("{\"Name\": \"$snapshot\", \"Component\": \"$COMPONENT\"}")
    done
    
    local snapshots_json
    snapshots_json=$(printf '%s\n' "${snapshot_refs[@]}" | jq -s '.')
    
    local data
    data=$(jq -n \
        --argjson snapshots "$snapshots_json" \
        --argjson force_overwrite "$FORCE_OVERWRITE" \
        --argjson signing "$SIGNING" \
        '{
            "Snapshots": $snapshots,
            "ForceOverwrite": $force_overwrite,
            "Signing": {
                "Skip": ($signing | not)
            }
        }')
    
    # Add passphrase if signing is enabled and passphrase provided
    if [[ "$SIGNING" == "true" && -n "$PASSPHRASE" ]]; then
        data=$(echo "$data" | jq --arg passphrase "$PASSPHRASE" '.Signing.Passphrase = $passphrase')
    fi
    
    # URL encode the prefix
    local encoded_prefix
    encoded_prefix=$(printf '%s' "$prefix" | jq -sRr @uri)
    
    local response
    response=$(api_request "PUT" "/publish/$encoded_prefix" "$data")
    
    if [[ $? -eq 0 ]]; then
        log_success "Updated publication: $prefix"
        return 0
    else
        log_error "Failed to update publication: $prefix"
        return 1
    fi
}

# Delete publication
delete_publication() {
    local prefix="$1"
    
    log_info "Deleting publication: $prefix"
    
    # URL encode the prefix
    local encoded_prefix
    encoded_prefix=$(printf '%s' "$prefix" | jq -sRr @uri)
    
    local response
    response=$(api_request "DELETE" "/publish/$encoded_prefix")
    
    if [[ $? -eq 0 ]]; then
        log_success "Deleted publication: $prefix"
        return 0
    else
        log_error "Failed to delete publication: $prefix"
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

# Handle snapshot subcommands
handle_snapshot_command() {
    if [[ -n "$SNAPSHOT_NAME" && -n "$SNAPSHOT_REPO" ]]; then
        # Create snapshot
        create_snapshot "$SNAPSHOT_NAME" "$SNAPSHOT_REPO" "$SNAPSHOT_DESCRIPTION"
    elif [[ -n "$SNAPSHOT_NAME" && -z "$SNAPSHOT_REPO" ]]; then
        # Show or delete snapshot
        if [[ "$COMMAND" == "delete" ]]; then
            delete_snapshot "$SNAPSHOT_NAME"
        else
            show_snapshot "$SNAPSHOT_NAME"
        fi
    else
        # List snapshots
        list_snapshots
    fi
}

# Main function
main() {
    parse_arguments "$@"
    validate_config
    
    log_info "Starting Aptly publication management"
    log_info "API Base: $APTLY_API_BASE"
    log_info "Command: $COMMAND"
    
    if [[ "$DRY_RUN" == "true" ]]; then
        log_warning "DRY RUN MODE - No actual changes will be made"
    fi
    
    case "$COMMAND" in
        list)
            list_publications
            ;;
        show)
            if [[ -z "$PUBLICATION_PREFIX" ]]; then
                log_error "Publication prefix is required for show command"
                exit 1
            fi
            show_publication "$PUBLICATION_PREFIX"
            ;;
        create)
            create_publication
            ;;
        update)
            if [[ -z "$PUBLICATION_PREFIX" ]]; then
                log_error "Publication prefix is required for update command"
                exit 1
            fi
            update_publication "$PUBLICATION_PREFIX"
            ;;
        refresh)
            if [[ -z "$PUBLICATION_PREFIX" ]]; then
                log_error "Publication prefix is required for refresh command"
                exit 1
            fi
            refresh_publication "$PUBLICATION_PREFIX"
            ;;
        delete)
            if [[ -z "$PUBLICATION_PREFIX" ]]; then
                log_error "Publication prefix is required for delete command"
                exit 1
            fi
            delete_publication "$PUBLICATION_PREFIX"
            ;;
        snapshot)
            handle_snapshot_command
            ;;
        *)
            log_error "Unknown command: $COMMAND"
            exit 1
            ;;
    esac
}

# Check if script is being sourced or executed
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi