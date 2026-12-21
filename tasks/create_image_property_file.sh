#!/bin/bash
set -e

################################################################################
# Create Image Property File
#
# This script reads the labels of a Docker image and creates an imageProperties
# YAML file containing image metadata and build dependencies. Web Adapter and
# Web Adapter Agent versions are read from the project's gradle.properties file.
# The file is then uploaded as a pipeline artifact.
#
# Environment Variables:
#   DOCKER_IMAGE_DIRECTORY   - Path to the directory containing imageId files
#   GRADLE_PROPERTIES_FILE   - Path to the project's gradle.properties file
#   TEMP_CONFIG_FILE_PATH    - Path to the configuration file for appending info
#   TEMP_ID                  - Temporary identifier for artifact naming
################################################################################

# Create a temporary folder for storing intermediate files
TMP_CUSTOM_DIR="$(mktemp -d -t ci-icm-XXXXXXXXXX)"
IMAGE_PROPERTIES_FILE="${TMP_CUSTOM_DIR}/imageProperties.yaml"

parse_image_reference() {
  local IMAGE_REFERENCE="$1"
  local REPOSITORY TAG REGISTRY IMAGE_NAME

  if [ -z "${IMAGE_REFERENCE}" ] || [[ "${IMAGE_REFERENCE}" = *"@"* ]] || [[ "${IMAGE_REFERENCE}" = *[[:space:]]* ]]; then
    return 1
  fi

  REPOSITORY="${IMAGE_REFERENCE%:*}"
  TAG="${IMAGE_REFERENCE##*:}"
  if [ "${REPOSITORY}" = "${IMAGE_REFERENCE}" ] || [ -z "${REPOSITORY}" ] || [ -z "${TAG}" ] || [[ "${REPOSITORY}" != */* ]]; then
    return 1
  fi

  REGISTRY="${REPOSITORY%%/*}"
  IMAGE_NAME="${REPOSITORY#*/}"
  if [ -z "${REGISTRY}" ] || [ -z "${IMAGE_NAME}" ]; then
    return 1
  fi

  printf '%s\t%s\t%s\t%s\n' "${REPOSITORY}" "${REGISTRY}" "${IMAGE_NAME}" "${TAG}"
}

create_image_object() {
  local TYPE="$1"
  local TAG="$2"
  local NAME="$3"
  local REGISTRY="$4"

  if [ -z "${TYPE}" ] || [ -z "${TAG}" ] || [ -z "${NAME}" ] || [ -z "${REGISTRY}" ]; then
    return 1
  fi

  jq -cn \
    --arg type "${TYPE}" \
    --arg tag "${TAG}" \
    --arg name "${NAME}" \
    --arg registry "${REGISTRY}" \
    '{type: $type, tag: $tag, name: $name, registry: $registry}'
}

append_web_image_entry_from_gradle() {
  local TYPE="$1"
  local PROPERTY_NAME="$2"
  local IMAGE_NAME="$3"
  local TAG ELEMENT_IMAGE_STRING
  local -x ELEMENT_IMAGE_OBJECT
  local -a PROPERTY_VALUES=()

  if [ ! -f "${GRADLE_PROPERTIES_FILE}" ]; then
    echo "##vso[task.logissue type=warning]Cannot resolve ${TYPE}: Gradle properties file does not exist: ${GRADLE_PROPERTIES_FILE}"
    return 0
  fi

  mapfile -t PROPERTY_VALUES < <(
    awk -v property_name="${PROPERTY_NAME}" '
      function trim(value) {
        sub(/^[[:space:]]+/, "", value)
        sub(/[[:space:]]+$/, "", value)
        return value
      }

      {
        sub(/\r$/, "")
        line = $0
        separator = index(line, "=")
        if (line ~ /^[[:space:]]*[#!]/ || separator == 0) {
          next
        }

        key = trim(substr(line, 1, separator - 1))
        if (key != property_name) {
          next
        }

        value = trim(substr(line, separator + 1))
        if (value ~ /^".*"[[:space:]]*(#.*)?$/) {
          sub(/^"/, "", value)
          sub(/"[[:space:]]*(#.*)?$/, "", value)
        } else {
          sub(/[[:space:]]*#.*/, "", value)
          value = trim(value)
        }
        if (value != "") {
          print value
        }
      }
    ' "${GRADLE_PROPERTIES_FILE}"
  )
  if [ "${#PROPERTY_VALUES[@]}" -ne 1 ] || [ -z "${PROPERTY_VALUES[0]}" ]; then
    echo "##vso[task.logissue type=warning]Cannot resolve ${TYPE}: expected exactly one '${PROPERTY_NAME}' value in ${GRADLE_PROPERTIES_FILE}, found ${#PROPERTY_VALUES[@]}"
    return 0
  fi

  TAG="${PROPERTY_VALUES[0]}"
  if [[ ! "${TAG}" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$ ]]; then
    echo "##vso[task.logissue type=warning]Cannot resolve ${TYPE}: '${PROPERTY_NAME}' value in ${GRADLE_PROPERTIES_FILE} is not a valid Docker tag"
    return 0
  fi

  echo "##[command] ${TYPE} version resolved — name: ${IMAGE_NAME}, tag: ${TAG}"
  ELEMENT_IMAGE_STRING="$(create_image_object "${TYPE}" "${TAG}" "${IMAGE_NAME}" "intershop")"
  echo "##[command] image entry: $(echo "${ELEMENT_IMAGE_STRING}" | jq -rc)"
  ELEMENT_IMAGE_OBJECT="${ELEMENT_IMAGE_STRING}" \
  yq -i '.images += eval(strenv(ELEMENT_IMAGE_OBJECT))' "${IMAGE_PROPERTIES_FILE}"
}

echo "##[section] Validating required environment variables"

echo "##[command] Checking: DOCKER_IMAGE_DIRECTORY"
if [ -z "${DOCKER_IMAGE_DIRECTORY}" ]; then
  echo "##[error] DOCKER_IMAGE_DIRECTORY variable is not set"
  exit 1
fi

if [ ! -d "${DOCKER_IMAGE_DIRECTORY}" ]; then
  echo "##[error] DOCKER_IMAGE_DIRECTORY does not exist: ${DOCKER_IMAGE_DIRECTORY}"
  exit 1
fi

echo "##[command] Locating image ID file in: ${DOCKER_IMAGE_DIRECTORY}"
mapfile -d '' -t IMAGE_FILES < <(find "${DOCKER_IMAGE_DIRECTORY}" -name '*-imageId.txt' -type f -print0)

if [ "${#IMAGE_FILES[@]}" -ne 1 ]; then
  echo "##[error] Expected exactly one image ID file in ${DOCKER_IMAGE_DIRECTORY}, found ${#IMAGE_FILES[@]}"
  exit 1
fi

IMAGE_FILE="${IMAGE_FILES[0]}"

echo "##[command] Reading image name from: ${IMAGE_FILE}"
mapfile -t IMAGE_LINES < <(tr -d '\r' < "${IMAGE_FILE}")

if [ "${#IMAGE_LINES[@]}" -ne 1 ] || [ -z "${IMAGE_LINES[0]}" ]; then
  echo "##[error] Expected exactly one non-empty image name in ${IMAGE_FILE}, found ${#IMAGE_LINES[@]} lines"
  exit 1
fi

IMAGE_NAME="${IMAGE_LINES[0]}"
if ! PARSED_IMAGE="$(parse_image_reference "${IMAGE_NAME}")"; then
  echo "##[error] Invalid image name format in ${IMAGE_FILE}"
  exit 1
fi

IFS=$'\t' read -r REPOSITORY REGISTRY IMAGE_BASE_NAME TAG <<< "${PARSED_IMAGE}"
echo "##[command] Image resolved — registry: ${REGISTRY}, name: ${IMAGE_BASE_NAME}, tag: ${TAG}"

echo "##[section] Generating imageProperties YAML file"
echo "##[command] Writing: ${IMAGE_PROPERTIES_FILE}"
CUSTOMIZATION_IMAGE_OBJECT="$(create_image_object "icm-customization" "${TAG}" "${IMAGE_BASE_NAME}" "${REGISTRY}")"
CUSTOMIZATION_DOCUMENT="$(jq -cn \
  --argjson image "${CUSTOMIZATION_IMAGE_OBJECT}" \
  '{images: [($image + {buildWith: []})]}')"
echo "${CUSTOMIZATION_DOCUMENT}" | yq -p=json -o=yaml '.' > "${IMAGE_PROPERTIES_FILE}"

if ! yq -e '.images[0].type == "icm-customization" and .images[0].tag != "" and .images[0].name != "" and .images[0].registry != ""' \
  "${IMAGE_PROPERTIES_FILE}" >/dev/null; then
  echo "##[error] Generated icm-customization image metadata is invalid"
  exit 1
fi

echo "##[section] Reading Docker image labels"
echo "##[command] Inspecting image: ${IMAGE_NAME}"
IMAGE_LABELS="$(docker inspect -f '{{ json .Config.Labels}}' "${IMAGE_NAME}")"

echo "##[command] Checking for 'build.with' label"
if ! BUILD_WITH_VALUE="$(echo "${IMAGE_LABELS}" | jq -er '."build.with" | select(type == "string" and length > 0)')"; then
  echo "##[error] The 'build.with' label was not found or is empty in image labels"
  exit 1
fi

echo "##[command] build.with = ${BUILD_WITH_VALUE}"

echo "##[section] Processing buildWith dependencies"
if [[ "${BUILD_WITH_VALUE}" = ,* ]] || [[ "${BUILD_WITH_VALUE}" = *, ]]; then
  echo "##[error] The 'build.with' label contains an empty dependency name"
  exit 1
fi

IFS=',' read -ra ELEMENTS <<< "${BUILD_WITH_VALUE}"
for ELEMENT in "${ELEMENTS[@]}"; do
  ELEMENT="${ELEMENT#"${ELEMENT%%[![:space:]]*}"}"
  ELEMENT="${ELEMENT%"${ELEMENT##*[![:space:]]}"}"
  if [ -z "${ELEMENT}" ]; then
    echo "##[error] The 'build.with' label contains an empty dependency name"
    exit 1
  fi

  echo "##[command] Processing element: ${ELEMENT}"

  ELEMENT_KEY="${ELEMENT}.version"
  if ! ELEMENT_VALUE="$(echo "${IMAGE_LABELS}" | jq -er --arg key "${ELEMENT_KEY}" '.[$key] | select(type == "string" and length > 0)')"; then
    echo "##[error] Label '${ELEMENT_KEY}' was not found or is empty in image labels"
    exit 1
  fi

  echo "##[command] ${ELEMENT_KEY} = ${ELEMENT_VALUE}"
  ELEMENT_IMAGE_STRING="$(create_image_object "buildWith" "${ELEMENT_VALUE}" "${ELEMENT}" "intershop")"
  echo "##[command] buildWith entry: $(echo "${ELEMENT_IMAGE_STRING}" | jq -rc)"
  ELEMENT_IMAGE_OBJECT="${ELEMENT_IMAGE_STRING}" \
  yq -i '.images[0].buildWith += eval(strenv(ELEMENT_IMAGE_OBJECT))' "${IMAGE_PROPERTIES_FILE}"
done

echo "##[section] Processing Web Adapter versions from Gradle properties"
append_web_image_entry_from_gradle "icm-web-webadapter" "icmWAVersion" "icm-webadapter"
append_web_image_entry_from_gradle "icm-web-webadapteragent" "icmWAAgentVersion" "icm-webadapteragent"

if ! yq -o=json '.' "${IMAGE_PROPERTIES_FILE}" | jq -e '
  def valid_image:
    (.type | type == "string" and length > 0) and
    (.tag | type == "string" and length > 0) and
    (.name | type == "string" and length > 0) and
    (.registry | type == "string" and length > 0);
  (.images | type == "array" and length > 0) and
  ([.images[] | select(.type == "icm-customization")] | length == 1) and
  all(.images[]; valid_image) and
  all(.images[];
    if has("buildWith") then (.buildWith | type == "array") else true end
  ) and
  all(.images[] | .buildWith[]?; valid_image)
' >/dev/null; then
  echo "##[error] Generated imageProperties file contains invalid image metadata"
  exit 1
fi

echo "##[section] imageProperties file contents"
cat "${IMAGE_PROPERTIES_FILE}"

echo "##[section] Uploading imageProperties file as pipeline artifact"
echo "##[command] Artifact: image_artifacts${TEMP_ID}"
echo "##vso[artifact.upload containerfolder=image;artifactname=image_artifacts${TEMP_ID}]${IMAGE_PROPERTIES_FILE}"

echo "##[section] Appending image info to configuration file"
cat >> "${TEMP_CONFIG_FILE_PATH}" <<EOF

# Created Docker image
    id:                             ${REPOSITORY}:${TAG}
EOF

echo "##[command] Setting pipeline variable: tag=${TAG}"
echo "##vso[task.setvariable variable=tag]${TAG}"

echo "##[section] Create image property file complete"
echo "##vso[task.setvariable variable=imageName]${IMAGE_BASE_NAME}"
echo "##vso[task.setvariable variable=registry]${REGISTRY}"