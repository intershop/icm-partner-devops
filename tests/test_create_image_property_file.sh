#!/bin/bash
set -uo pipefail

REPOSITORY_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROCESS_SCRIPT="${REPOSITORY_DIR}/tasks/create_image_property_file.sh"
TEST_ROOT="$(mktemp -d -t icm-image-properties-test-XXXXXXXXXX)"
IMAGE_REGISTRY="local.icm-image-properties-test"
IMAGE_TAG="1.0.0-local"
PASSED=0
FAILED=0
IMAGES=()

cleanup() {
  local image
  for image in "${IMAGES[@]}"; do
    docker image rm --force "${image}" >/dev/null 2>&1 || true
  done
  rm -rf "${TEST_ROOT}"
}
trap cleanup EXIT

fail_case() {
  echo "FAIL: $1"
  return 1
}

for command in docker jq yq; do
  if ! command -v "${command}" >/dev/null 2>&1; then
    echo "Required command is not available: ${command}"
    exit 1
  fi
done

if ! docker info >/dev/null 2>&1; then
  echo "Docker daemon is not available."
  exit 1
fi

run_case() {
  local scenario="$1"
  local labels="$2"
  local gradle_properties="$3"
  local expected_mode="$4"
  local expected_value="$5"
  local expected_warning="${6:-}"
  local case_dir="${TEST_ROOT}/${scenario}"
  local image_name="${IMAGE_REGISTRY}/${scenario}:${IMAGE_TAG}"
  local output status properties_file actual_file
  local -a label_args=()

  mkdir -p "${case_dir}/image-id" "${case_dir}/tmp"
  printf '%s\n' "${image_name}" > "${case_dir}/image-id/${scenario}-imageId.txt"
  printf '%s\n' "${gradle_properties}" > "${case_dir}/gradle.properties"
  : > "${case_dir}/config.md"
  cat > "${case_dir}/Dockerfile" <<'EOF'
FROM scratch
LABEL icm.partner.devops.test="true"
EOF

  if ! echo "${labels}" | jq -e 'type == "object"' >/dev/null; then
    fail_case "${scenario}: invalid label definition"
    return 1
  fi

  while IFS=$'\t' read -r label_name label_value; do
    label_args+=(--label "${label_name}=${label_value}")
  done < <(echo "${labels}" | jq -r 'to_entries[] | [.key, (.value | tostring)] | @tsv')

  if ! docker build --quiet \
    --file "${case_dir}/Dockerfile" \
    --tag "${image_name}" \
    "${label_args[@]}" \
    "${case_dir}" > "${case_dir}/docker-build.log" 2>&1; then
    fail_case "${scenario}: dummy image build failed"
    cat "${case_dir}/docker-build.log"
    return 1
  fi
  IMAGES+=("${image_name}")

  if output="$(
    TMPDIR="${case_dir}/tmp" \
    DOCKER_IMAGE_DIRECTORY="${case_dir}/image-id" \
    GRADLE_PROPERTIES_FILE="${case_dir}/gradle.properties" \
    TEMP_CONFIG_FILE_PATH="${case_dir}/config.md" \
    TEMP_ID="-local-${scenario}" \
    bash "${PROCESS_SCRIPT}" 2>&1
  )"; then
    status=0
  else
    status=$?
  fi
  printf '%s\n' "${output}" > "${case_dir}/process.log"

  if [[ "${expected_mode}" == "failure" ]]; then
    if [[ "${status}" -eq 0 ]]; then
      fail_case "${scenario}: process unexpectedly succeeded"
      return 1
    fi
    if ! grep -Fq "${expected_value}" "${case_dir}/process.log"; then
      fail_case "${scenario}: expected error '${expected_value}' was not logged"
      cat "${case_dir}/process.log"
      return 1
    fi
    return 0
  fi

  if [[ "${status}" -ne 0 ]]; then
    fail_case "${scenario}: process failed"
    cat "${case_dir}/process.log"
    return 1
  fi

  mapfile -t properties_files < <(find "${case_dir}/tmp" -name 'imageProperties.yaml' -type f)
  if [[ "${#properties_files[@]}" -ne 1 ]]; then
    fail_case "${scenario}: expected one generated imageProperties.yaml, found ${#properties_files[@]}"
    return 1
  fi
  properties_file="${properties_files[0]}"
  actual_file="${case_dir}/actual-images.json"
  yq -o=json '.images' "${properties_file}" > "${actual_file}"

  if ! jq -e --argjson expected "${expected_value}" '. == $expected' "${actual_file}" >/dev/null; then
    fail_case "${scenario}: generated image metadata differs from expected"
    echo "Expected:"
    echo "${expected_value}" | jq -S .
    echo "Actual:"
    jq -S . "${actual_file}"
    return 1
  fi

  if [[ -n "${expected_warning}" ]]; then
    if ! grep -Fq "${expected_warning}" "${case_dir}/process.log"; then
      fail_case "${scenario}: expected warning '${expected_warning}' was not logged"
      return 1
    fi
  elif grep -Fq '##vso[task.logissue type=warning]' "${case_dir}/process.log"; then
    fail_case "${scenario}: unexpected warning was logged"
    return 1
  fi

  return 0
}

run_test() {
  local name="$1"
  shift
  if run_case "${name}" "$@"; then
    echo "PASS: ${name}"
    PASSED=$((PASSED + 1))
  else
    FAILED=$((FAILED + 1))
  fi
}

COMPLETE_LABELS='{
  "build.with":"icm-as, headless, f_solr_cloud",
  "icm-as.version":"14.5.0",
  "headless.version":"4.2.1",
  "f_solr_cloud.version":"7.3.0"
}'
COMPLETE_GRADLE_PROPERTIES=$'icmWAVersion = 2.10.2\nicmWAAgentVersion=6.0.1 # active agent'
COMPLETE_EXPECTED="$(jq -cn '[
  {
    "type":"icm-customization",
    "tag":"1.0.0-local",
    "name":"complete",
    "registry":"local.icm-image-properties-test",
    "buildWith":[
      {"type":"buildWith","tag":"14.5.0","name":"icm-as","registry":"intershop"},
      {"type":"buildWith","tag":"4.2.1","name":"headless","registry":"intershop"},
      {"type":"buildWith","tag":"7.3.0","name":"f_solr_cloud","registry":"intershop"}
    ]
  },
  {"type":"icm-web-webadapter","tag":"2.10.2","name":"icm-webadapter","registry":"intershop"},
  {"type":"icm-web-webadapteragent","tag":"6.0.1","name":"icm-webadapteragent","registry":"intershop"}
]')"
run_test complete "${COMPLETE_LABELS}" "${COMPLETE_GRADLE_PROPERTIES}" success "${COMPLETE_EXPECTED}"

MINIMAL_LABELS='{
  "build.with":"icm-as",
  "icm-as.version":"14.5.0"
}'
MINIMAL_EXPECTED="$(jq -cn '[
  {
    "type":"icm-customization",
    "tag":"1.0.0-local",
    "name":"minimal",
    "registry":"local.icm-image-properties-test",
    "buildWith":[
      {"type":"buildWith","tag":"14.5.0","name":"icm-as","registry":"intershop"}
    ]
  },
  {"type":"icm-web-webadapter","tag":"2.10.2","name":"icm-webadapter","registry":"intershop"},
  {"type":"icm-web-webadapteragent","tag":"6.0.1","name":"icm-webadapteragent","registry":"intershop"}
]')"
run_test minimal "${MINIMAL_LABELS}" "${COMPLETE_GRADLE_PROPERTIES}" success "${MINIMAL_EXPECTED}"

GRADLE_PARSING_PROPERTIES=$'\n\n\n   icmWAVersion       =       2.10.2       # active WA version\n\n\n# icmWAAgentVersion=6.0.1\n\n\n'
GRADLE_PARSING_EXPECTED="$(jq -cn '[
  {
    "type":"icm-customization",
    "tag":"1.0.0-local",
    "name":"gradle-properties-parsing",
    "registry":"local.icm-image-properties-test",
    "buildWith":[
      {"type":"buildWith","tag":"14.5.0","name":"icm-as","registry":"intershop"}
    ]
  },
  {
    "type":"icm-web-webadapter",
    "tag":"2.10.2",
    "name":"icm-webadapter",
    "registry":"intershop"
  }
]')"
run_test gradle-properties-parsing \
  "${MINIMAL_LABELS}" \
  "${GRADLE_PARSING_PROPERTIES}" \
  success \
  "${GRADLE_PARSING_EXPECTED}" \
  "expected exactly one 'icmWAAgentVersion' value"

CRLF_GRADLE_PROPERTIES=$'  icmWAVersion = "2.10.2"\r\nicmWAVersionExtra=9.9.9\r\nicmWAAgentVersion=6.0.1#release\r\n'
run_test gradle-properties-edge-cases \
  "${MINIMAL_LABELS}" \
  "${CRLF_GRADLE_PROPERTIES}" \
  success \
  "${MINIMAL_EXPECTED//minimal/gradle-properties-edge-cases}"

WA_ONLY_AGENT_GRADLE=$'icmWAAgentVersion=6.0.1'
WA_ONLY_AGENT_EXPECTED="$(jq -cn '[
  {
    "type":"icm-customization",
    "tag":"1.0.0-local",
    "name":"missing-wa-property",
    "registry":"local.icm-image-properties-test",
    "buildWith":[
      {"type":"buildWith","tag":"14.5.0","name":"icm-as","registry":"intershop"}
    ]
  },
  {"type":"icm-web-webadapteragent","tag":"6.0.1","name":"icm-webadapteragent","registry":"intershop"}
]')"
run_test missing-wa-property "${MINIMAL_LABELS}" "${WA_ONLY_AGENT_GRADLE}" success \
  "${WA_ONLY_AGENT_EXPECTED}" "expected exactly one 'icmWAVersion' value"

INVALID_WA_GRADLE=$'icmWAVersion = "2.10.2 # invalid"\nicmWAAgentVersion=6.0.1'
run_test invalid-wa-property "${MINIMAL_LABELS}" "${INVALID_WA_GRADLE}" success \
  "${WA_ONLY_AGENT_EXPECTED//missing-wa-property/invalid-wa-property}" \
  "is not a valid Docker tag"

DUPLICATE_WA_GRADLE=$'icmWAVersion=2.10.2\nicmWAVersion=2.11.0\nicmWAAgentVersion=6.0.1'
run_test duplicate-wa-property "${MINIMAL_LABELS}" "${DUPLICATE_WA_GRADLE}" success \
  "${WA_ONLY_AGENT_EXPECTED//missing-wa-property/duplicate-wa-property}" \
  "expected exactly one 'icmWAVersion' value"

MISSING_VERSION_LABELS='{
  "build.with":"icm-as, headless",
  "icm-as.version":"14.5.0"
}'
run_test missing-version-label "${MISSING_VERSION_LABELS}" "${COMPLETE_GRADLE_PROPERTIES}" failure \
  "Label 'headless.version' was not found or is empty"

TRAILING_COMMA_LABELS='{
  "build.with":"icm-as,",
  "icm-as.version":"14.5.0"
}'
run_test trailing-build-with-comma "${TRAILING_COMMA_LABELS}" "${COMPLETE_GRADLE_PROPERTIES}" failure \
  "The 'build.with' label contains an empty dependency name"

echo
echo "Passed: ${PASSED}"
echo "Failed: ${FAILED}"

if [[ "${FAILED}" -ne 0 ]]; then
  exit 1
fi
