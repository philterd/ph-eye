#!/bin/bash -e
#
# Usage: ./push-docker-images.sh [--no-gpu]
#
#   Pushes one CPU image per model. GPU images are also pushed by default.
#   Pass --no-gpu to skip pushing the GPU images.
#
#   Requires trivy (https://trivy.dev), which scans every image before anything
#   is pushed. It stops if an image has a HIGH or CRITICAL vulnerability with a
#   fix available, or if a version tag is already published with another image.
#   Set SKIP_SCAN=1 to push without the scan, or OVERWRITE=1 to replace a
#   published version.
#
#   Examples:
#     ./push-docker-images.sh           # pushes CPU + GPU images
#     ./push-docker-images.sh --no-gpu  # pushes CPU images only

# For app.py, and .trivyignore, which trivy reads from the working directory.
cd "$(dirname "$0")"

GPU=true

while [[ $# -gt 0 ]]; do
    case "$1" in
        --no-gpu) GPU=false ;;
        *) echo "Unknown option: $1"; exit 1 ;;
    esac
    shift
done

VERSION=$(grep -m1 '__version__' app.py | sed 's/.*"\(.*\)".*/\1/')

MODELS=(pii_en_small pii_en_xsmall pii_en_medium pii_en_large pii_base hospitals medical_conditions french_persons french_medical)

# The default English model, pii_en_small, has its CPU image also pushed as "latest" and its
# GPU image as "latest-gpu" (see build-docker-images.sh).

IMAGE=philterd/ph-eye
TAGS=()
for MODEL in "${MODELS[@]}"; do TAGS+=("${VERSION}-${MODEL}"); done
TAGS+=(latest)
if [ "$GPU" = true ]; then
    for MODEL in "${MODELS[@]}"; do TAGS+=("${VERSION}-${MODEL}-gpu"); done
    TAGS+=(latest-gpu)
fi

# Trivy would pull an image that is not here, and scan that instead.
for TAG in "${TAGS[@]}"; do
    docker image inspect "${IMAGE}:${TAG}" > /dev/null 2>&1 || {
        echo "error: ${IMAGE}:${TAG} is not built. Run ./build-docker-images.sh" >&2
        exit 1
    }
done

if [ "${OVERWRITE:-0}" != "1" ]; then
    for TAG in "${TAGS[@]}"; do
        case "$TAG" in latest|latest-gpu) continue ;; esac
        if FOUND=$(docker buildx imagetools inspect "${IMAGE}:${TAG}" --format '{{.Manifest.Digest}}' 2>&1); then
            # The same image is allowed, so a push that failed partway can be run again.
            [[ "$(docker image inspect "${IMAGE}:${TAG}" --format '{{json .RepoDigests}}')" == *"${IMAGE}@${FOUND}"* ]] || {
                echo "error: ${IMAGE}:${TAG} is already published. Set OVERWRITE=1 to replace it." >&2
                exit 1
            }
        elif [[ "$FOUND" != *": not found"* ]]; then
            echo "error: could not check whether ${IMAGE}:${TAG} is published: ${FOUND}" >&2
            exit 1
        fi
    done
fi

if [ "${SKIP_SCAN:-0}" = "1" ]; then
    echo "warning: skipping the vulnerability scan (SKIP_SCAN=1)" >&2
else
    for TAG in "${TAGS[@]}"; do
        echo "Scanning ${IMAGE}:${TAG}"
        trivy image --scanners vuln --ignore-unfixed --severity HIGH,CRITICAL \
            --exit-code 1 --no-progress "${IMAGE}:${TAG}" || {
            echo "error: not pushed: the scan failed or found vulnerabilities that have a fix." >&2
            echo "       Rebuild with the fixes, or record an exception in .trivyignore." >&2
            exit 1
        }
    done
fi

for TAG in "${TAGS[@]}"; do
    echo "Pushing ${IMAGE}:${TAG}..."
    docker push "${IMAGE}:${TAG}"
    echo "Pushed ${IMAGE}:${TAG}"
done
