#!/bin/bash

# Aptly Repository Lifecycle Management Script
# Manages repository tasks like pruning old package versions,
# keeping only the specified number of recent versions per architecture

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
KEEP_VERSIONS=3
REPOSITORIES=()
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
Usage: $0 <command> [options] [repositories...]

This script manages Aptly repository lifecycle tasks.

Commands:
    prune       Remove old package versions, keeping only the N most recent versions per architecture
    list        List packages in repositories with version information
    info        Show repository information and statistics

Prune Options:
    -k, --keep N           Number of versions to keep per package/architecture (default: $KEEP_VERSIONS)
    -a, --api-base URL     Aptly server base URL (or set APTLY_API_BASE env var, /api path added automatically)
    -t, --token TOKEN      Aptly API token (optional, for authenticated instances)
    -v, --verbose          Enable verbose output
    -n, --dry-run          Show what would be done without actually doing it
    -h, --help             Show this help message

Arguments:
    repositories           Repository names to manage (if none specified, all repositories)

Examples:
    # Prune all repositories, keeping 3 versions per architecture
    $0 prune -a https://apt.example.com -t mytoken

    # Prune specific repositories, keeping 5 versions per architecture
    $0 prune --keep 5 main-repo testing-repo

    # List packages in repositories (using localhost Aptly)
    $0 list -a http://localhost:8080 main-repo testing-repo

    # Show repository information
    $0 info -a http://localhost:8080

    # Dry run to see what would be pruned
    $0 prune --dry-run --verbose -a http://localhost:8080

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
        prune|list|info)
            ;;
        *)
            log_error "Unknown command: $COMMAND"
            usage
            exit 1
            ;;
    esac

    while [[ $# -gt 0 ]]; do
        case $1 in
            -k|--keep)
                KEEP_VERSIONS="$2"
                if ! [[ "$KEEP_VERSIONS" =~ ^[0-9]+$ ]] || [[ "$KEEP_VERSIONS" -lt 1 ]]; then
                    log_error "Keep versions must be a positive integer"
                    exit 1
                fi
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
                REPOSITORIES+=("$1")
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

# Get list of all repositories
get_repositories() {
    log_debug "Fetching repository list"
    
    local response
    response=$(api_request "GET" "/repos")
    
    if [[ $? -eq 0 ]]; then
        echo "$response" | jq -r '.[].Name'
    else
        log_error "Failed to fetch repository list"
        return 1
    fi
}

# Get packages in a repository
get_repository_packages() {
    local repo="$1"
    
    log_debug "Fetching packages for repository: $repo"
    
    local response
    response=$(api_request "GET" "/repos/$repo/packages")
    
    if [[ $? -eq 0 ]]; then
        echo "$response"
    else
        log_error "Failed to fetch packages for repository: $repo"
        return 1
    fi
}

# Parse package key to extract name, version, and architecture
parse_package_key() {
    local package_key="$1"
    
    # Package keys are in format: Parch name version hash
    # Extract components using regex
    if [[ "$package_key" =~ ^P([^[:space:]]+)[[:space:]]+([^[:space:]]+)[[:space:]]+([^[:space:]]+)[[:space:]]+([^[:space:]]+)$ ]]; then
        local arch="${BASH_REMATCH[1]}"
        local name="${BASH_REMATCH[2]}"
        local version="${BASH_REMATCH[3]}"
        local hash="${BASH_REMATCH[4]}"
        
        printf "%s\t%s\t%s\t%s\n" "$name" "$version" "$arch" "$hash"
    else
        log_warning "Could not parse package key: $package_key"
        return 1
    fi
}

# Compare package versions using dpkg --compare-versions
compare_versions() {
    local version1="$1"
    local version2="$2"
    
    if dpkg --compare-versions "$version1" gt "$version2"; then
        echo "gt"
    elif dpkg --compare-versions "$version1" lt "$version2"; then
        echo "lt"
    else
        echo "eq"
    fi
}

# Get packages to prune from a repository
get_packages_to_prune() {
    local repo="$1"
    local keep_versions="$2"
    
    log_info "Analyzing packages in repository: $repo"
    
    # Get all packages in the repository
    local packages_json
    packages_json=$(get_repository_packages "$repo")
    
    if [[ $? -ne 0 ]]; then
        return 1
    fi
    
    # Parse package keys and group by name and architecture
    declare -A package_versions
    
    while IFS= read -r package_key; do
        if [[ -n "$package_key" ]]; then
            local parsed
            parsed=$(parse_package_key "$package_key")
            
            if [[ $? -eq 0 ]]; then
                local name version arch hash
                IFS=$'\t' read -r name version arch hash <<< "$parsed"
                
                local group_key="${name}:${arch}"
                
                if [[ -n "${package_versions[$group_key]:-}" ]]; then
                    package_versions[$group_key]+=$'\n'"$version $package_key"
                else
                    package_versions[$group_key]="$version $package_key"
                fi
            fi
        fi
    done < <(echo "$packages_json" | jq -r '.[]')
    
    # For each package group, determine which versions to prune
    local packages_to_prune=()
    
    for group_key in "${!package_versions[@]}"; do
        IFS=':' read -r name arch <<< "$group_key"
        log_debug "Processing $name for architecture $arch"
        
        # Sort versions in descending order (newest first)
        local sorted_versions=()
        while IFS= read -r line; do
            if [[ -n "$line" ]]; then
                sorted_versions+=("$line")
            fi
        done < <(echo "${package_versions[$group_key]}" | sort -t' ' -k1,1V -r)
        
        local version_count=${#sorted_versions[@]}
        log_debug "Found $version_count versions of $name:$arch"
        
        # Keep only the specified number of versions
        if [[ $version_count -gt $keep_versions ]]; then
            local prune_count=$((version_count - keep_versions))
            log_info "Will prune $prune_count old versions of $name:$arch"
            
            # Add old versions to prune list
            for ((i=keep_versions; i<version_count; i++)); do
                local version_info="${sorted_versions[$i]}"
                local version package_key
                version=$(echo "$version_info" | cut -d' ' -f1)
                package_key=$(echo "$version_info" | cut -d' ' -f2-)
                
                packages_to_prune+=("$package_key")
                log_debug "Marking for pruning: $name $version ($arch)"
            done
        else
            log_debug "Keeping all $version_count versions of $name:$arch (within limit)"
        fi
    done
    
    printf '%s\n' "${packages_to_prune[@]}"
}

# Remove package from repository
remove_package_from_repo() {
    local repo="$1"
    local package_key="$2"
    
    log_info "Removing package from $repo: $package_key"
    
    # URL encode the package key
    local encoded_key
    encoded_key=$(printf '%s' "$package_key" | jq -sRr @uri)
    
    local response
    response=$(api_request "DELETE" "/repos/$repo/packages" "{\"PackageRefs\": [\"$package_key\"]}")
    
    if [[ $? -eq 0 ]]; then
        log_success "Removed package: $package_key"
        return 0
    else
        log_error "Failed to remove package: $package_key"
        return 1
    fi
}

# Prune old versions in repositories
prune_repositories() {
    local repos_to_process=("${REPOSITORIES[@]}")
    
    # If no repositories specified, get all repositories
    if [[ ${#repos_to_process[@]} -eq 0 ]]; then
        log_info "No repositories specified, processing all repositories"
        mapfile -t repos_to_process < <(get_repositories)
        
        if [[ $? -ne 0 ]] || [[ ${#repos_to_process[@]} -eq 0 ]]; then
            log_error "Failed to get repository list or no repositories found"
            return 1
        fi
    fi
    
    log_info "Pruning repositories with keep_versions=$KEEP_VERSIONS"
    
    local total_removed=0
    
    for repo in "${repos_to_process[@]}"; do
        log_info "Processing repository: $repo"
        
        local packages_to_prune
        mapfile -t packages_to_prune < <(get_packages_to_prune "$repo" "$KEEP_VERSIONS")
        
        if [[ $? -ne 0 ]]; then
            log_error "Failed to analyze packages in repository: $repo"
            continue
        fi
        
        local removed_count=0
        
        for package_key in "${packages_to_prune[@]}"; do
            if [[ -n "$package_key" ]]; then
                if remove_package_from_repo "$repo" "$package_key"; then
                    ((removed_count++))
                    ((total_removed++))
                fi
            fi
        done
        
        if [[ $removed_count -eq 0 ]]; then
            log_info "No packages pruned from repository: $repo"
        else
            log_success "Pruned $removed_count packages from repository: $repo"
        fi
    done
    
    log_success "Pruning complete. Total packages removed: $total_removed"
}

# List packages in repositories
list_packages() {
    local repos_to_process=("${REPOSITORIES[@]}")
    
    # If no repositories specified, get all repositories
    if [[ ${#repos_to_process[@]} -eq 0 ]]; then
        mapfile -t repos_to_process < <(get_repositories)
        
        if [[ $? -ne 0 ]] || [[ ${#repos_to_process[@]} -eq 0 ]]; then
            log_error "Failed to get repository list or no repositories found"
            return 1
        fi
    fi
    
    for repo in "${repos_to_process[@]}"; do
        echo -e "\n${BLUE}Repository: $repo${NC}"
        echo "----------------------------------------"
        
        local packages_json
        packages_json=$(get_repository_packages "$repo")
        
        if [[ $? -ne 0 ]]; then
            log_error "Failed to get packages for repository: $repo"
            continue
        fi
        
        # Group packages by name and architecture
        declare -A package_groups
        
        while IFS= read -r package_key; do
            if [[ -n "$package_key" ]]; then
                local parsed
                parsed=$(parse_package_key "$package_key")
                
                if [[ $? -eq 0 ]]; then
                    local name version arch hash
                    IFS=$'\t' read -r name version arch hash <<< "$parsed"
                    
                    local group_key="${name}:${arch}"
                    
                    if [[ -n "${package_groups[$group_key]:-}" ]]; then
                        package_groups[$group_key]+=$'\n'"$version"
                    else
                        package_groups[$group_key]="$version"
                    fi
                fi
            fi
        done < <(echo "$packages_json" | jq -r '.[]')
        
        # Display packages grouped by name and architecture
        for group_key in $(printf '%s\n' "${!package_groups[@]}" | sort); do
            IFS=':' read -r name arch <<< "$group_key"
            local versions="${package_groups[$group_key]}"
            local version_count
            version_count=$(echo "$versions" | wc -l)
            
            echo -n "$name ($arch): "
            echo "$versions" | sort -V | tr '\n' ' '
            echo " [$version_count versions]"
        done
    done
}

# Show repository information
show_repository_info() {
    local repos
    mapfile -t repos < <(get_repositories)
    
    if [[ $? -ne 0 ]] || [[ ${#repos[@]} -eq 0 ]]; then
        log_error "Failed to get repository list or no repositories found"
        return 1
    fi
    
    echo -e "${BLUE}Aptly Repository Information${NC}"
    echo "==============================="
    
    for repo in "${repos[@]}"; do
        echo -e "\n${GREEN}Repository: $repo${NC}"
        
        local packages_json
        packages_json=$(get_repository_packages "$repo")
        
        if [[ $? -eq 0 ]]; then
            local package_count
            package_count=$(echo "$packages_json" | jq '. | length')
            echo "  Total packages: $package_count"
            
            # Count unique package names
            local unique_packages
            unique_packages=$(echo "$packages_json" | jq -r '.[]' | while read -r package_key; do
                parse_package_key "$package_key" | cut -f1
            done | sort -u | wc -l)
            echo "  Unique packages: $unique_packages"
        else
            echo "  Error retrieving package information"
        fi
    done
}

# Main function
main() {
    parse_arguments "$@"
    validate_config
    
    log_info "Starting Aptly repository lifecycle management"
    log_info "API Base: $APTLY_API_BASE"
    log_info "Command: $COMMAND"
    
    if [[ "$DRY_RUN" == "true" ]]; then
        log_warning "DRY RUN MODE - No actual changes will be made"
    fi
    
    case "$COMMAND" in
        prune)
            prune_repositories
            ;;
        list)
            list_packages
            ;;
        info)
            show_repository_info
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