# shellcheck shell=sh
archive_digest() {
    awk -v file="$2" '$2 == file {print $1; found++} END {exit found != 1}' "$1"
}

# Shared by the BusyBox ash and Bash stages. A checkout without Git LFS
# contains small text pointers. Only use a file if its actual bytes match.
bundled_archive() {
    [ -f "$1" ] || return 1
    if printf '%s  %s\n' "$2" "$1" | sha256sum -c - >/dev/null 2>&1; then
        echo "Using $1" >&2
        return 0
    fi
    echo "Skipping $1 (LFS pointer or checksum mismatch)" >&2
    return 1
}
