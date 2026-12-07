#!/usr/bin/env bash
set -eo pipefail

# Download and update sandpaper workflow files from an upstream repository
#
# usage:
#   bash update-workflows.sh [--upstream VERSION] [--clean PATTERN] [--force-update [true|false]]
#
# args:
#   --upstream, -u  - a version number or branch name from which to fetch the workflows. By default,
#     this is fetched from the latest release tag from https://github.com/carpentries/workbench-workflows
#   --clean, -c     - files to clean as a pattern. Example: .yaml will clean all the yaml
#     files, but will leave the yml files alone.
#   --force-update, -f - force the workflow update even when the versions match.
#
# Example 1: Use the main branch workflow versions, removing all existing .yaml files first
#
# bash update-workflows.sh --upstream main --clean .yaml
#
# Example 2: Use a specific release workflow version, only updating files that differ
#
# bash update-workflows.sh --upstream 0.18.3
#
# Example 3: Get the latest release, only updating files that differ
#
# bash update-workflows.sh

usage() {
  cat <<'EOF'
Usage: update-workflows.sh [--upstream VERSION] [--clean PATTERN] [--force-update [true|false]]

Options:
  -u, --upstream VERSION      Version or branch to fetch from the workbench-workflows repo.
  -c, --clean PATTERN         File pattern to remove before copying workflow files, typically '.yaml'.
  -f, --force [BOOL]          Force the update even when versions already match, default false.
  -h, --help                  Show this help text.
EOF
}

# Fail if we aren't in a sandpaper repository
if [[ -r .github/workflows/workflows-version.txt || -r .github/workflows/sandpaper-version.txt ]]; then
  echo "" > /dev/null
else
  echo "::error::This is not a Carpentries Workbench lesson repository"
  exit 1
fi

WF_REPO="https://github.com/carpentries/workbench-workflows/archive/refs"
SOURCE=""
BODY=""

# Set variables needed
UPSTREAM="latest"
CLEAN=""
FORCE_UPDATE="false"

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    -u|--upstream)
      if [[ $# -lt 2 ]]; then
        echo "::error::Missing value for --upstream"
        exit 1
      fi
      UPSTREAM="$2"
      shift 2
      ;;
    -c|--clean)
      if [[ $# -lt 2 ]]; then
        echo "::error::Missing value for --clean"
        exit 1
      fi
      CLEAN="$2"
      shift 2
      ;;
    -f|--force)
      if [[ $# -ge 2 && "$2" != -* ]]; then
        FORCE_UPDATE="$2"
        shift 2
      else
        FORCE_UPDATE="true"
        shift
      fi
      ;;
    *)
      echo "::error::Unknown argument: $1"
      usage
      exit 1
      ;;
  esac
done

FORCE_UPDATE="${FORCE_UPDATE,,}"
case "${FORCE_UPDATE}" in
  true|1|yes|y) FORCE_UPDATE="true" ;;
  false|0|no|n|"") FORCE_UPDATE="false" ;;
  *) echo "::warning::Unknown force value '${FORCE_UPDATE}', defaulting to false."; FORCE_UPDATE="false" ;;
esac

# Get the current version of the workflow files if it exists
CURRENT=""
if [[ -r .github/workflows/workflows-version.txt ]]; then
  CURRENT=$(cat .github/workflows/workflows-version.txt)
elif [[ -r .github/workflows/sandpaper-version.txt ]]; then
  CURRENT=$(cat .github/workflows/sandpaper-version.txt)
fi

# Show the version information
echo "::group::Inputs"
echo "Requested version: ${UPSTREAM}"
echo "Clean:             ${CLEAN}"
echo "Force update:      ${FORCE_UPDATE}"
echo "::endgroup::"

GHTOKEN_HEADER=""
if [[ ${GITHUB_TOKEN} ]]; then
  echo "::notice::Using provided GITHUB_TOKEN for API requests."
  GHTOKEN_HEADER="Authorization: Bearer ${GITHUB_TOKEN}"
else
  echo "::notice::No GITHUB_TOKEN provided. API requests may be rate limited."
fi

if [[ ${UPSTREAM} == 'latest' ]]; then
  # resolve latest release
  INFO=$(curl -s -H "Accept: application/json" -H "${GHTOKEN_HEADER}" https://api.github.com/repos/carpentries/workbench-workflows/releases/${UPSTREAM})
  UPSTREAM=$(echo "${INFO}" | jq -r .tag_name)
  if [[ ${UPSTREAM} == "null" ]]; then
    ERROR_CODE=$(echo "${INFO}" | jq -r .status)
    ERROR_MESSAGE=$(echo "${INFO}" | jq -r .message)
    echo "::error::Unable to resolve latest release tag from GitHub API."
    echo "::error::Unable to resolve latest release tag from GitHub API." >> $GITHUB_STEP_SUMMARY
    echo "" >> $GITHUB_STEP_SUMMARY
    echo "Status: ${ERROR_CODE}" >> $GITHUB_STEP_SUMMARY
    echo "Message: ${ERROR_MESSAGE}" >> $GITHUB_STEP_SUMMARY
    echo "" >> $GITHUB_STEP_SUMMARY
    echo "Please re-run this workflow!" >> $GITHUB_STEP_SUMMARY
    exit 1
  fi
  BODY=$(echo "${INFO}" | jq -r .body)
  SOURCE="${WF_REPO}/tags/${UPSTREAM}.tar.gz"
elif [[ ${UPSTREAM} =~ [0-9]+\.[0-9]+\.[0-9]+ ]]; then
  # if input matches version number
  SOURCE="${WF_REPO}/tags/${UPSTREAM}.tar.gz"
else
  # assume branch name
  INFO=$(curl -s -H "Accept: application/json" -H "${GHTOKEN_HEADER}" https://api.github.com/repos/carpentries/workbench-workflows/branches/${UPSTREAM})
  SHA=$(echo ${INFO} | jq -r .commit.sha)
  if [[ ${SHA} == "null" ]]; then
    ERROR_CODE=$(echo "${INFO}" | jq -r .status)
    ERROR_MESSAGE=$(echo "${INFO}" | jq -r .message)
    echo "::error::Unable to resolve branch '${UPSTREAM}' from GitHub API."
    echo "::error::Unable to resolve branch '${UPSTREAM}' from GitHub API." >> $GITHUB_STEP_SUMMARY
    echo "" >> $GITHUB_STEP_SUMMARY
    echo "Status: ${ERROR_CODE}" >> $GITHUB_STEP_SUMMARY
    echo "Message: ${ERROR_MESSAGE}" >> $GITHUB_STEP_SUMMARY
    echo "" >> $GITHUB_STEP_SUMMARY
    echo "Please re-run this workflow with a valid branch name for the carpentries/workbench-workflows repository." >> $GITHUB_STEP_SUMMARY
    exit 1
  fi
  BODY=$(curl -s -H "${GHTOKEN_HEADER}" https://api.github.com/repos/carpentries/workbench-workflows/git/commits/${SHA} | jq -r .message)
  SOURCE="${WF_REPO}/heads/${UPSTREAM}.tar.gz"
fi

# Create a temporary directory for the sandpaper resource files to land in
TMP=$(mktemp -d)

# Show the version information
echo "::group::Version Information"
echo "Current version:   ${CURRENT}"
echo "Requested version: ${UPSTREAM}"
echo "::endgroup::"

# Copy the contents if the versions do not match or the caller explicitly forces an update.
if [[ ${CURRENT} != ${UPSTREAM} || ${FORCE_UPDATE} == "true" ]]; then
  if [[ ${CLEAN} ]]; then
    echo "::group::Cleaning all ${CLEAN} workflow files"
    if [[ $(grep '^\.' <<< ${CLEAN}) ]]; then
      rm -fv .github/workflows/*${CLEAN}
    else
      rm -fv .github/workflows/${CLEAN}
    fi

    echo "::endgroup::"
  fi
  echo "::group::Copying files"
  curl -L ${SOURCE} | \
    tar -C ${TMP} --strip-components=1 --wildcards -xzv */workflows/*
  cp -v ${TMP}/workflows/* .github/workflows/
  echo "::endgroup::"
  NEEDS_UPDATE=$(git status --porcelain)
  if [[ ${NEEDS_UPDATE} ]]; then
    echo "old=$(echo ${CURRENT})" >> $GITHUB_OUTPUT
    echo "new=$(echo ${UPSTREAM})" >> $GITHUB_OUTPUT
    echo "date=$(date --utc -Iminutes)" >> $GITHUB_OUTPUT
    echo "body=$(echo ${BODY})" >> $GITHUB_OUTPUT
    echo "Updating version number to ${UPSTREAM}"
    echo ${UPSTREAM} > .github/workflows/workflows-version.txt

    # finally if .github/workflows/sandpaper-version.txt exists, delete it
    if [[ -e .github/workflows/sandpaper-version.txt ]]; then
      echo "Removing old sandpaper-version.txt ..."
      rm .github/workflows/sandpaper-version.txt
    fi
  else
    echo "${CURRENT} contains the latest version of the workflow files."
  fi
  rm -r ${TMP}
else
  echo "Nothing to update!"
fi
