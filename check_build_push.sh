#!/usr/bin/env bash
set -euo pipefail

# ---------- config (all env-overridable) ----------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_IMAGE="${BASE_IMAGE:-dunglas/frankenphp}"
IMAGE="${IMAGE:-arifnd/frala}"
TAG_FILE="${TAG_FILE:-$SCRIPT_DIR/tags.txt}"
DIGESTS_FILE="${DIGESTS_FILE:-$SCRIPT_DIR/digests.txt}"
PLATFORMS="${PLATFORMS:-linux/amd64,linux/arm64}"

# Remote base digest lookup retries for transient registry/network failures.
REMOTE_FETCH_ATTEMPTS="${REMOTE_FETCH_ATTEMPTS:-3}"
REMOTE_FETCH_RETRY_DELAY="${REMOTE_FETCH_RETRY_DELAY:-2}"

# Build cache: use the GitHub Actions cache in CI; no-op locally.
declare -a BUILD_CACHE_ARGS=()
if [[ -n "${GITHUB_ACTIONS:-}" ]]; then
    BUILD_CACHE_ARGS=(--cache-from type=gha --cache-to type=gha,mode=max)
fi

# Single source of truth for the moving-alias tags.
# Deliberately pinned one PHP release behind the newest tag in tags.txt: a fresh
# release (e.g. php8.6) is built and published as its own tag first, and only
# becomes latest/alpine once it has settled. Override with LATEST_PHP to promote.
LATEST_PHP="${LATEST_PHP:-php8.5}"
declare -A TAG_ALIASES=(["$LATEST_PHP"]="latest" ["${LATEST_PHP}-alpine"]="alpine")

# Tag selection: first script argument wins, then TARGET_TAG, then "all".
TARGET_TAG="${1:-${TARGET_TAG:-all}}"
[[ -z "$TARGET_TAG" ]] && TARGET_TAG="all"

# ---------- helpers ----------
trim() {
    local s=$1
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "$s"
}

require_cmd() {
    command -v "$1" >/dev/null 2>&1 || {
        echo "❌ Missing required command: $1" >&2
        exit 1
    }
}

# Verify the toolchain needed for multi-platform builds before any tag runs.
preflight() {
    require_cmd docker
    docker info >/dev/null 2>&1 || {
        echo "❌ Docker daemon is not running" >&2
        exit 1
    }
    docker buildx version >/dev/null 2>&1 || {
        echo "❌ Docker buildx is not available" >&2
        exit 1
    }
    docker buildx inspect --bootstrap >/dev/null 2>&1 || {
        echo "❌ No usable buildx builder" >&2
        exit 1
    }
    [[ -r "$TAG_FILE" ]] || {
        echo "❌ Cannot read tag file: $TAG_FILE" >&2
        exit 1
    }
}

# Yield the trimmed, non-comment tags from TAG_FILE, one per line.
read_tags() {
    local tag
    while IFS= read -r tag || [[ -n "$tag" ]]; do
        tag="$(trim "$tag")"
        [[ -z "$tag" || "$tag" =~ ^# ]] && continue
        printf '%s\n' "$tag"
    done < "$TAG_FILE"
}

apply_aliases() {
    local tag=$1
    local -a aliases
    [[ -n "${TAG_ALIASES[$tag]:-}" ]] || return 0
    read -ra aliases <<< "${TAG_ALIASES[$tag]}"
    local alias
    for alias in "${aliases[@]}"; do
        echo "🔖 Applying alias $alias → $tag"
        docker buildx imagetools create -t "${IMAGE}:${alias}" "${IMAGE}:${tag}"
    done
}

build_and_push() {
    local tag=$1
    docker buildx build \
        --platform "${PLATFORMS}" \
        ${BUILD_CACHE_ARGS[@]+"${BUILD_CACHE_ARGS[@]}"} \
        --build-arg IMAGE_TAG="$tag" \
        -t "${IMAGE}:${tag}" \
        --push \
        .
}

# Fetch the remote manifest digest, retrying transient registry/network failures.
fetch_remote_digest() {
    local tag=$1 attempt=1 delay="$REMOTE_FETCH_RETRY_DELAY" output
    while (( attempt <= REMOTE_FETCH_ATTEMPTS )); do
        if output="$(docker buildx imagetools inspect "${BASE_IMAGE}:${tag}" \
            --format '{{.Manifest.Digest}}' 2>/dev/null)" && [[ -n "$output" ]]; then
            printf '%s\n' "$output"
            return 0
        fi
        if (( attempt < REMOTE_FETCH_ATTEMPTS )); then
            echo "⚠️ Failed to fetch digest for ${BASE_IMAGE}:${tag} (attempt ${attempt}/${REMOTE_FETCH_ATTEMPTS}); retrying in ${delay}s..." >&2
            sleep "$delay"
            delay=$(( delay * 2 ))
        fi
        attempt=$(( attempt + 1 ))
    done
    return 1
}

# Only carry a tag over when a previous digest exists (avoids blank rows).
carry_over() {
    local tag=$1
    if [[ -n "${LOCAL_DIGESTS[$tag]:-}" ]]; then
        echo "$tag ${LOCAL_DIGESTS[$tag]}" >> "$TMP_DIGESTS"
    fi
}

# ---------- preflight ----------
preflight

# ---------- state ----------
declare -A LOCAL_DIGESTS=()
declare -a FAILED_TAGS=()

if [[ -f "$DIGESTS_FILE" ]]; then
    while read -r tag digest; do
        [[ -z "$tag" || "$tag" =~ ^# ]] && continue
        LOCAL_DIGESTS["$tag"]="$digest"
    done < "$DIGESTS_FILE"
fi

changed=0

# Write results to a temp file, then swap in atomically.
TMP_DIGESTS="$(mktemp)"
trap 'rm -f "$TMP_DIGESTS"' EXIT

# ---------- main ----------
while IFS= read -r TAG; do
    # Non-target tags are carried over unchanged.
    if [[ "$TARGET_TAG" != "all" && "$TAG" != "$TARGET_TAG" ]]; then
        carry_over "$TAG"
        continue
    fi

    echo "==============================="
    echo " Processing tag: $TAG"
    echo "==============================="

    if ! REMOTE_DIGEST="$(fetch_remote_digest "$TAG")"; then
        echo "❌ Cannot fetch remote digest for ${BASE_IMAGE}:${TAG} after ${REMOTE_FETCH_ATTEMPTS} attempt(s)." >&2
        exit 1
    fi

    echo "Stored digest: ${LOCAL_DIGESTS[$TAG]:-<none>}"
    echo "Remote digest: $REMOTE_DIGEST"

    if [[ "${LOCAL_DIGESTS[$TAG]:-}" == "$REMOTE_DIGEST" ]]; then
        echo "ℹ️ Digest unchanged. Keeping old digest."
        carry_over "$TAG"
        continue
    fi

    echo "🛠️ Digest changed → building image for $TAG ($PLATFORMS)"

    if ! build_and_push "$TAG"; then
        echo "⚠️ Build/push failed for $TAG. Keeping old digest."
        carry_over "$TAG"
        FAILED_TAGS+=("$TAG:build")
        continue
    fi

    if ! apply_aliases "$TAG"; then
        echo "⚠️ Alias tagging failed for $TAG (image itself pushed)"
        FAILED_TAGS+=("$TAG:alias")
    fi

    echo "$TAG $REMOTE_DIGEST" >> "$TMP_DIGESTS"
    echo "✅ Digest updated for tag $TAG"
    changed=1
done < <(read_tags)

mv "$TMP_DIGESTS" "$DIGESTS_FILE"

if [[ "$changed" -eq 0 ]]; then
    echo "No digest changes detected."
else
    echo "Digest file updated with changes."
fi

# ---------- summary ----------
if (( ${#FAILED_TAGS[@]} > 0 )); then
    echo "❌ Failed tags: ${FAILED_TAGS[*]}" >&2
    exit 1
fi
