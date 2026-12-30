#!/bin/sh
#
# Copyright (c) 2019-2025 Mondoo, Inc.
# License: Apache License, Version 2.0
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
#
# The Mondoo installation script installs cnspec and mql on supported
# Linux distros and macOS using its native package manager.
#
# Use this command to install cnspec and mql on your system with this script:
#
# sh -c "$(curl -sSL https://install.mondoo.com/sh/mql)"
#
# The script detects the operating system and uses the appropriate package.
# To override the automatic detection, you can set the -i flag to specify
# the package type explicitly (supported on macOS).
#
# Supported package types are:
# - pkg (macOS)
# - brew (macOS)
#
# (Optional) To authenticate the installation, you can provide a Mondoo
# Registration Token with the -t flag. The token is used to authenticate
# the client with Mondoo Platform. Systemd services are only activated
# if Mondoo is properly authenticated.
#
# This script is POSIX sh compatible.
# If you find anything that violates these constraints, please reach out.
# See: https://unix.stackexchange.com/questions/73750/difference-between-function-foo-and-foo

MONDOO_PRODUCT_NAME="mondoo package for mql and cnspec" # product name
MONDOO_PKG_NAME="mondoo" # pkg name in the package repository
MONDOO_BINARY="cnspec" # binary that we search for

# read flags
MONDOO_INSTALLER=''
MONDOO_SERVICE=''
MONDOO_HARDENING=''
MONDOO_REGISTRATION_TOKEN=''

TIMER='60'
SPLAY='60'
ANNOTATION=''
NAME=''
UPDATES_URL=''
PROVIDERS_URL=''  # deprecated, use -U (UPDATES_URL)
API_PROXY=''
API_ENDPOINT=''

print_usage() {
  echo "usage: [-i] [-s] [-t token] [-u] [-U url] [-x proxy] [-e api_endpoint] [-c channel] [-H hardening]" >&2
  echo "  Options: " >&2
  echo "    -i <installer>:     Select a specific installer, options are:" >&2
  echo "                        macOS: brew, pkg" >&2
  echo "    -s <service>:       Enables the cnspec service for the system. This option requires a registration token" >&2
  echo "                        options are: enable" >&2
  echo "    -t <token>:         Registration Token to authenticate with" >&2
  echo "                        Mondoo Platform" >&2
  echo "    -u <updater>:       Enables the Mondoo auto updater for the system." >&2
  echo "                        options are: enable" >&2
  echo "    -r <timer>:         Change the scan interval." >&2
  echo "                        Default 60 minutes" >&2
  echo "    -y <splay>:         Change the splay." >&2
  echo "                        Default 60 minutes" >&2
  echo "    -n <name>:          Set asset name." >&2
  echo "                        Default uses hostname" >&2
  echo "    -a <annotation>:    Set annotations as key/value pairs (e.g., foo=bar,biz=bap)." >&2
  echo "                        Adds these annotations to the mondoo.yml. (default [])" >&2
  echo "    -p <providers_url>: (Deprecated) Set custom URL where providers are downloaded from." >&2
  echo "                        Use -U instead." >&2
  echo "    -c <channel>:       Release channel to install from: stable or preview." >&2
  echo "                        Default stable. preview installs the newest" >&2
  echo "                        release candidate; it does not downgrade back." >&2
  echo "    -U <updates_url>:  Set the updates URL for mql and provider updates." >&2
  echo "    -x <proxy>:        Set the HTTP(S) proxy for the whole install (e.g., http://proxy:3128):" >&2
  echo "                        downloads, package installation, cnspec login (--api-proxy)" >&2
  echo "                        and the auto updater. Auto-detected from https_proxy or" >&2
  echo "                        http_proxy if not set." >&2
  echo "    -e <api_endpoint>: Set the Mondoo API endpoint cnspec registers with and" >&2
  echo "                        stores in mondoo.yml (e.g., https://api.internal.example.com)." >&2
  echo "                        Default is the endpoint in the registration token." >&2
  echo "    -H <hardening>:     Turns the hardened systemd settings for the cnspec service on or off" >&2
  echo "                        (memory and CPU limits and a few hardening options). Requires" >&2
  echo "                        -s enable and cnspec 14.12.0 or newer from the deb or rpm package." >&2
  echo "                        options are: enable, disable" >&2
}

while getopts 'i:s:u:vt:vr:y:n:a:p:U:x:e:c:H:' flag; do
  case "${flag}" in
    i) MONDOO_INSTALLER="${OPTARG}" ;;
    s) MONDOO_SERVICE="${OPTARG}" ;;
    t) MONDOO_REGISTRATION_TOKEN="${OPTARG}" ;;
    u) MONDOO_AUTOUPDATER="${OPTARG}" ;;
    r) TIMER="${OPTARG}" ;;
    y) SPLAY="${OPTARG}" ;;
    n) NAME="${OPTARG}" ;;
    a) ANNOTATION="${OPTARG}" ;;
    p) PROVIDERS_URL="${OPTARG}"; echo "WARNING: -p is deprecated, use -U instead" >&2 ;;
    U) UPDATES_URL="${OPTARG}" ;;
    x) API_PROXY="${OPTARG}" ;;
    e) API_ENDPOINT="${OPTARG}" ;;
    c) MONDOO_CHANNEL="${OPTARG}"
       case "${MONDOO_CHANNEL}" in
         stable|preview) ;;
         *) echo "unknown channel '${MONDOO_CHANNEL}', expected stable or preview" >&2
            exit 1 ;;
       esac ;;
    H) MONDOO_HARDENING="${OPTARG}"
       case "${MONDOO_HARDENING}" in
         enable|disable) ;;
         *) echo "unknown hardening option '${MONDOO_HARDENING}', expected enable or disable" >&2
            exit 1 ;;
       esac ;;
    *) print_usage
       fail ;;
  esac
done

# -H changes the settings of the cnspec service, so it only makes sense when
# this run manages that service. Checked here, before anything is installed.
if [ -n "${MONDOO_HARDENING}" ] && [ "${MONDOO_SERVICE}" != "enable" ]; then
  echo "-H ${MONDOO_HARDENING} requires -s enable" >&2
  exit 1
fi

# Proxy
# -----
# -x has to reach every network call this script makes, not only 'cnspec
# login': curl, apt/yum/zypper and brew all honor the standard *_proxy
# variables, so publish it there once. An explicit -x wins over an inherited
# proxy variable; without -x, an inherited one becomes the API proxy so every
# later step (login, auto updater) sees the same value.
#
# Both the http and https forms are set. Mondoo's own repositories are https,
# but 'apt update' refreshes the distribution's repositories first and those
# are plain http on Debian and Ubuntu, so an https-only proxy leaves the
# install dead at its first step on exactly the networks -x exists for.
apply_proxy_env() {
  if [ -z "$API_PROXY" ]; then
    API_PROXY="${https_proxy:-${HTTPS_PROXY:-${http_proxy:-${HTTP_PROXY:-}}}}"
  fi
  if [ -n "$API_PROXY" ]; then
    # This value is written into the root-owned cron job and launchd plist
    # further down, so it is checked once here rather than escaped three times
    # later. The character set is what a proxy URL needs; anything else --
    # quotes, semicolons, spaces, XML metacharacters -- is refused rather than
    # quoted, because a value that needs quoting to be safe in a file we
    # generate is a value we do not want.
    case "$API_PROXY" in
      *[!A-Za-z0-9:/._@%+~-]*)
        red "The proxy URL contains characters that are not allowed: ${API_PROXY}"
        echo "If it carries credentials, percent-encode them (for example ! as %21)." >&2
        fail
        ;;
    esac
    https_proxy="$API_PROXY"
    HTTPS_PROXY="$API_PROXY"
    http_proxy="$API_PROXY"
    HTTP_PROXY="$API_PROXY"
    export https_proxy HTTPS_PROXY http_proxy HTTP_PROXY
  fi
}
apply_proxy_env

# define colors
end="\033[0m"
red="\033[0;31m"
redb="\033[1;31m"
lightblue="\033[0;36m"
lightblueb="\033[1;36m"
green="\033[0;32m"
greenb="\033[1;32m"
purple="\033[0;35m"
purpleb="\033[1;35m"

red() { printf '%b\n' "${red}${1}${end}"; }
red_bold() { printf '%b\n' "${redb}${1}${end}"; }
green() { printf '%b\n' "${green}${1}${end}"; }
green_bold() { printf '%b\n' "${greenb}${1}${end}"; }
lightblue() { printf '%b\n' "${lightblue}${1}${end}"; }
lightblue_bold() { printf '%b\n' "${lightblueb}${1}${end}"; }
purple() { printf '%b\n' "${purple}${1}${end}"; }
purple_bold() { printf '%b\n' "${purpleb}${1}${end}"; }

on_error() {
  _exit_ok=true  # prevent re-entry from the EXIT trap
  red "The ${MONDOO_PRODUCT_NAME} install script encountered a problem. For assistance, please join our community on GitHub Discussions."
  echo
  echo "* Mondoo Community GitHub Discussions https://github.com/orgs/mondoohq/discussions"
  echo
  echo "* GitHub: https://github.com/mondoohq/installer"
  echo
}

# POSIX-compatible error trap: EXIT fires on every exit, so we use a
# wrapper that calls on_error only for truly unexpected failures.
# Any code path that prints its own message calls fail() instead of
# bare "exit 1", which sets the guard to suppress the generic message.
_exit_ok=false
trap '[ "$_exit_ok" = true ] || on_error' EXIT

# Use fail() for intentional error exits that already print a message.
# Use "_exit_ok=true; exit 0" for successful exits.
fail() {
  _exit_ok=true
  exit 1
}

purple_bold "${MONDOO_PRODUCT_NAME} Installer"
purple "
                        .-.
                        : :
,-.,-.,-. .--. ,-.,-. .-' : .--.  .--. ™
: ,. ,. :' .; :: ,. :' .; :' .; :' .; :
:_;:_;:_;\`.__.':_;:_;\`.__.'\`.__.'\`.__.
"

printf '\nWelcome to the %s installer. We\nwill auto-detect your operating system to determine the best installation\nmethod. If you experience any issues, please reach us at:\n\n  * Mondoo Community GitHub Discussions:\n    https://github.com/orgs/mondoohq/discussions\n\nThis installer is licensed under the Apache License, Version 2.0\n\n  * GitHub:\n  https://github.com/mondoohq/installer\n\n' "${MONDOO_PRODUCT_NAME}"

if [ "${MONDOO_INSTALLER}" != '' ]; then
  printf '\nUser defined package type: %s\n' "$MONDOO_INSTALLER"
fi

if [ "${MONDOO_SERVICE}" != '' ]; then
  printf '\nMondoo Service creation enabled\n'
fi

if [ "${MONDOO_AUTOUPDATER}" != '' ]; then
  printf '\nMondoo auto updater creation enabled\n'
fi

if [ "${MONDOO_HARDENING}" != '' ]; then
  printf '\nMondoo Service hardening: %s\n' "$MONDOO_HARDENING"
fi

# Detect operating system
# -----------------------
# Store detected value in $OS
KNOWN_DISTRIBUTION="(RedHat|Red Hat|CentOS|Debian|Ubuntu|openKylin|openSUSE|Amazon|SUSE|Arch Linux|AlmaLinux|Rocky Linux|EulerOS|openEuler|OpenCloudOS|Azure Linux)"
DISTRIBUTION="$(
  lsb_release -d 2>/dev/null | grep -Eo "$KNOWN_DISTRIBUTION" ||
    grep -m1 -Eo "$KNOWN_DISTRIBUTION" /etc/os-release 2>/dev/null ||
    grep -Eo "$KNOWN_DISTRIBUTION" /etc/issue 2>/dev/null ||
    uname -s
)"

if [ "$DISTRIBUTION" = "Darwin" ]; then
  OS="macOS"
# openKylin is Debian-based with apt but ships no /etc/debian_version
elif [ -f /etc/debian_version ] || [ "$DISTRIBUTION" = "Debian" ] || [ "$DISTRIBUTION" = "Ubuntu" ] || [ "$DISTRIBUTION" = "openKylin" ]; then
  OS="Debian"
elif [ "$AWS_EXECUTION_ENV" = "CloudShell" ] || [ "$POWERSHELL_DISTRIBUTION_CHANNEL" = "CloudShell" ]; then
  OS="CloudShell"
elif [ -f /etc/redhat-release ] || [ "$DISTRIBUTION" = "RedHat" ] || [ "$DISTRIBUTION" = "CentOS" ] || [ "$DISTRIBUTION" = "Amazon" ] || [ "$DISTRIBUTION" = "AlmaLinux" ] || [ "$DISTRIBUTION" = "Rocky Linux" ] || [ "$DISTRIBUTION" = "EulerOS" ] || [ "$DISTRIBUTION" = "openEuler" ]; then
  OS="RedHat"
elif [ -f /etc/photon-release ] || [ "$DISTRIBUTION" = "Photon" ]; then
  # NOTE: it requires tdnf >= 2.1.2-3.ph3, before remote http gpg keys were not supported
  OS="RedHat"
# OpenCloudOS and Azure Linux are rpm based but ship no /etc/redhat-release
elif [ -f /etc/opencloudos-release ] || [ -f /etc/azurelinux-release ] || [ "$DISTRIBUTION" = "OpenCloudOS" ] || [ "$DISTRIBUTION" = "Azure Linux" ]; then
  OS="RedHat"
# openSUSE and SUSE use /etc/SuSE-release
elif [ -f /etc/SuSE-release ] || [ "$DISTRIBUTION" = "SUSE" ] || [ "$DISTRIBUTION" = "openSUSE" ]; then
  OS="Suse"
elif [ -f /etc/arch-release ] || [ "$DISTRIBUTION" = "Arch" ]; then
  OS="Arch"
fi

# Installation detection
# ----------------------
# Note: https://stackoverflow.com/questions/592620/how-can-i-check-if-a-program-exists-from-a-bash-script
# To be POSIX-compatible, we will use 'command' instead of 'hash' or 'type'.
#
MONDOO_BINARY_PATH="${MONDOO_BINARY}" # default expects the binary in default path
MONDOO_EXECUTABLE=""
MONDOO_INSTALLED=false
UserAgent="MondooInstallScript/1.0 (+https://mondoo.com/) ShellScript ($OS $DISTRIBUTION)"

detect_mondoo() {
  # Include possible installation locations in $PATH
  PATH=$PATH:/Library/Mondoo/bin:/usr/local/bin:/opt/homebrew/bin:/opt/homebrew/sbin
  MONDOO_EXECUTABLE="$(command -v "$MONDOO_BINARY")"
  if [ -x "$MONDOO_EXECUTABLE" ]; then
    MONDOO_INSTALLED=true
    CURRENT_VERSION=$(cnspec version 2>/dev/null | cut -d' ' -f2)
  else
    MONDOO_INSTALLED=false
  fi
}
# need to run this once initially
detect_mondoo

# Sudo command
# ------------
# Used for all privileged calls. If the script is run as root, this is not required.

# Resolved once rather than per call: before this file gained a single sudo_cmd
# the branch was taken at definition time, and an install drives it often enough
# that the fork per invocation is pure waste.
MONDOO_EUID="$(id -u)"

sudo_cmd() {
  if [ "$MONDOO_EUID" = "0" ]; then
    "$@"
  elif [ ! -x "$(command -v sudo)" ]; then
    red "This command needs to run with elevated privileges, but we could not find the 'sudo' command in your path (\$PATH)."
    echo "The command we tried to run is: $*"
    fail
  else
    # sudo resets the environment by default (env_reset), which silently drops
    # the *_proxy variables apt/yum/zypper need to reach the repositories
    # through the proxy. Hand them across explicitly; 'env' is portable where
    # sudo --preserve-env is not.
    #
    # no_proxy travels with them: without it a host the user deliberately
    # excluded keeps being excluded in this shell and starts going through the
    # proxy under sudo, which is a difference nobody would think to look for.
    _sudo_proxy="${https_proxy:-${HTTPS_PROXY:-${http_proxy:-${HTTP_PROXY:-}}}}"
    if [ -n "$_sudo_proxy" ]; then
      sudo env \
        "https_proxy=$_sudo_proxy" "HTTPS_PROXY=$_sudo_proxy" \
        "http_proxy=$_sudo_proxy" "HTTP_PROXY=$_sudo_proxy" \
        "no_proxy=${no_proxy:-${NO_PROXY:-}}" "NO_PROXY=${no_proxy:-${NO_PROXY:-}}" \
        "$@"
    else
      sudo "$@"
    fi
  fi
}

# Portable setup
# --------------

detect_portable() {
  if [ -x "${MONDOO_BINARY}" ]; then
    MONDOO_EXECUTABLE="$(pwd)/${MONDOO_BINARY}"
    MONDOO_BINARY_PATH="./${MONDOO_BINARY}"
    MONDOO_INSTALLED=true
  fi
}

# Map `uname -m` onto the architecture names the published artifacts use.
#
# Both deb and rpm files are named with Go's architecture names
# (mondoo_13.38.1_linux_amd64.rpm, not x86_64), so one mapping serves every
# package type and the portable archive alike.
detect_arch() {
  ARCH_DETECT="$(uname -m)"
  case "$ARCH_DETECT" in
  "x86_64") ARCH="amd64" ;;
  "i386") ARCH="386" ;;
  "aarch64_be") ARCH="arm64" ;;
  "aarch64") ARCH="arm64" ;;
  "armv8b") ARCH="arm64" ;;
  "armv8l") ARCH="arm64" ;;
  "s390x") ARCH="s390x" ;;
  *)
    red "${MONDOO_PRODUCT_NAME} does not support the (${ARCH_DETECT}) architecture."
    fail
    ;;
  esac
}

# Download the packages for the requested channel and leave their paths in
# MONDOO_CHANNEL_PACKAGES, for the caller to hand to its package manager.
#
# apt, yum and zypper each install from one repository with a single stream and
# no notion of a channel -- the apt suite is even called `stable`, which is a
# Debian suite name and nothing to do with our channels. A preview release
# cannot be expressed there at all. The packages themselves are published under
# their version like every other artifact, so fetch them and install the files.
#
# All three are fetched, not just mondoo, because mondoo is a metapackage:
#
#   mondoo  Depends: cnspec (>= <version>)
#   cnspec  Depends: mql
#
# Installing mondoo alone fails on unmet dependencies, because the dependency
# would normally be resolved from the repository we are deliberately not using.
# Handing all three to the package manager in one invocation lets it resolve
# them against each other. They release in lockstep on one version, so the same
# version string names all three.
fetch_channel_packages() {
  _ext="$1"

  # curl is a new prerequisite on this path, not an inherited one. The stable
  # yum path never fetches anything itself -- it writes a repository file and
  # lets yum do the downloading -- so a minimal RHEL image without curl installs
  # the stable release perfectly well and only fails once a channel is asked
  # for. Without this check the failure surfaces later as an empty version and
  # "could not determine the latest version from the preview channel", which
  # blames the channel for a missing command.
  if [ ! -x "$(command -v curl)" ]; then
    red "This script needs the 'curl' command to install from the ${MONDOO_CHANNEL} channel, but we could not find 'curl' in your path (\$PATH)."
    fail
  fi

  detect_arch
  detect_latest_version

  MONDOO_CHANNEL_PACKAGES=""
  MONDOO_CHANNEL_PKGDIR="$(mktemp -d)"

  for _pkg in mql cnspec mondoo; do
    _file="${_pkg}_${MONDOO_LATEST_VERSION}_linux_${ARCH}.${_ext}"
    _url="https://releases.mondoo.com/${_pkg}/${MONDOO_LATEST_VERSION}/${_file}"

    echo "  Downloading ${_file}"
    if ! curl -A "${UserAgent}" --retry 3 --retry-delay 10 -fsSL "${_url}" -o "${MONDOO_CHANNEL_PKGDIR}/${_file}"; then
      red "\nCould not download ${_url}"
      purple "  The ${MONDOO_CHANNEL} channel may not publish ${_ext} packages for ${ARCH} yet."
      rm -rf "${MONDOO_CHANNEL_PKGDIR}"
      fail
    fi

    MONDOO_CHANNEL_PACKAGES="${MONDOO_CHANNEL_PACKAGES} ${MONDOO_CHANNEL_PKGDIR}/${_file}"
  done
}

# Remove the packages fetch_channel_packages downloaded.
#
# The package manager has copied what it needs into its own database by now, so
# the files are dead weight -- and they are not small. The failure path inside
# fetch_channel_packages cleans up its own mess; this is the successful one.
cleanup_channel_packages() {
  [ -n "${MONDOO_CHANNEL_PKGDIR:-}" ] || return 0
  rm -rf "${MONDOO_CHANNEL_PKGDIR}"
  MONDOO_CHANNEL_PKGDIR=""
  MONDOO_CHANNEL_PACKAGES=""
}

# Resolve the version to install from the channel's pointer document.
#
# This used to scrape the directory listing for the first thing shaped like
# N.N.N, which broke the moment pre-releases were published: the pattern has no
# hyphen in it, so `14.0.0-rc.3/` was read as `14.0.0` — a version that does not
# exist, giving a 404 download rather than an error anyone could read.
#
# latest.json and preview.json are the published contract, carry exactly one
# version, and are what the install service and the self-updater already use.
detect_latest_version() {
  channel_doc="latest.json"
  if [ "${MONDOO_CHANNEL}" = "preview" ]; then
    channel_doc="preview.json"
  fi

  MONDOO_LATEST_VERSION="$(curl -A "${UserAgent}" -fsSL \
    "https://releases.mondoo.com/${MONDOO_PKG_NAME}/${channel_doc}" 2>/dev/null \
    | grep -o '"version"[[:space:]]*:[[:space:]]*"[^"]*"' \
    | head -n1 \
    | sed 's/.*"\([^"]*\)"$/\1/')"

  if [ -z "${MONDOO_LATEST_VERSION}" ]; then
    red "Could not determine the latest ${MONDOO_PKG_NAME} version from the ${MONDOO_CHANNEL:-stable} channel."
    fail
  fi
}

install_portable() {
  FAIL=false
  if [ ! -x "$(command -v tar)" ]; then
    FAIL=true
    red "This script needs the 'tar' command, but we could not find 'tar' in your path (\$PATH)."
  fi
  if [ ! -x "$(command -v curl)" ]; then
    FAIL=true
    red "This script needs the 'curl' command, but we could not find 'curl' in your path (\$PATH)."
  fi
  if [ $FAIL = true ]; then fail; fi

  case "$OS" in
  "macOS") SYSTEM="darwin" ;;
  *) SYSTEM="linux" ;;
  esac

  detect_arch

  detect_latest_version

  FILE="${MONDOO_BINARY}_${MONDOO_LATEST_VERSION}_${SYSTEM}_${ARCH}.tar.gz"
  URL="https://releases.mondoo.com/${MONDOO_BINARY}/${MONDOO_LATEST_VERSION}/${FILE}"

  echo "Downloading the latest version of ${MONDOO_PRODUCT_NAME} from: $URL"
  curl -A "${UserAgent}" "${URL}" | tar xz

  detect_portable
  if [ -z "$MONDOO_EXECUTABLE" ]; then
    red "We could not find the '${MONDOO_BINARY}' executable in the present working directory."
    fail
  fi

  purple_bold "We installed a portable version of ${MONDOO_BINARY} to $PWD"
  case ":$PATH:" in
    *":$PWD:"*) ;;
    *)
      purple_bold "For convenience, add the following line to your shell profile"
      purple_bold "export PATH=\$PATH:$PWD"
      ;;
  esac
}

# macOS installer
# ---------------

configure_macos_installer() {
  # auto-detect installer type
  if [ "${MONDOO_INSTALLER}" = "" ] && [ -x "$(command -v brew)" ]; then
      MONDOO_INSTALLER="brew"
  else
      MONDOO_INSTALLER="pkg"
  fi

  # Brew may be installed but the pkg being used instead
  pkgutil --pkg-info=com.mondoo.client 2>/dev/null >/dev/null && MONDOO_INSTALLER="pkg"

  if [ "${MONDOO_INSTALLER}" = "brew" ]; then
    # Homebrew doesn't support empty metapackages, so we redefine the package name to cnspec
    MONDOO_PKG_NAME="cnspec"

    # Since Homebrew 6.0.0, formulae from non-official taps must be trusted before
    # they can be loaded. Installing (or upgrading) by fully qualified name trusts
    # just that formula, so users don't have to trust the whole tap or run
    # 'brew trust' themselves. See: https://docs.brew.sh/Tap-Trust
    MONDOO_BREW_TAP="mondoohq/mondoo"
    MONDOO_BREW_FORMULA="${MONDOO_BREW_TAP}/${MONDOO_PKG_NAME}"

    mondoo_install() {
      purple_bold "\n* Configuring brew sources for Mondoo Repository via 'brew tap'"
      brew tap "${MONDOO_BREW_TAP}"

      purple_bold "\n* Installing ${MONDOO_PRODUCT_NAME} via 'brew install'"
      brew install "${MONDOO_BREW_FORMULA}" -q
    }

    mondoo_update() {
      purple_bold "\n* Upgrade ${MONDOO_PRODUCT_NAME} via 'brew upgrade'"
      if brew tap | grep mondoolabs/mondoo >/dev/null; then
        purple_bold "  - Legacy tap already exists, uninstalling Mondoo and re-installing from new tap"
        brew uninstall "${MONDOO_PKG_NAME}" && brew untap mondoolabs/mondoo
        brew tap "${MONDOO_BREW_TAP}" && brew install "${MONDOO_BREW_FORMULA}"
      else
        brew upgrade "${MONDOO_BREW_FORMULA}" -q
      fi
    }

  elif [ "${MONDOO_INSTALLER}" = "pkg" ]; then
    mondoo_install() {
      detect_latest_version
      if [ "${CURRENT_VERSION}" != "${MONDOO_LATEST_VERSION}" ]
      then
        FILE="${MONDOO_PKG_NAME}_${MONDOO_LATEST_VERSION}_darwin_universal.pkg"
        URL="https://releases.mondoo.com/${MONDOO_PKG_NAME}/${MONDOO_LATEST_VERSION}/${FILE}"

        purple_bold "\n* Downloading ${MONDOO_PRODUCT_NAME} Universal Package for Mac"
        curl -A "${UserAgent}" -s "${URL}" -o "/tmp/${FILE}"

        purple_bold "\n* Installing ${MONDOO_PRODUCT_NAME} via 'installer -pkg'"
        sudo_cmd /usr/sbin/installer -pkg "/tmp/${FILE}" -target /

        purple_bold "\n* Cleaning up downloaded package"
        rm "/tmp/${FILE}"
      else
        purple_bold "\n* Latest ${MONDOO_PRODUCT_NAME} is already installed."
      fi
    }
    mondoo_update() { mondoo_install "$@"; }
  fi
}

# Arch Linux installer
# --------------------

configure_archlinux_installer() {
  # The method is AUR either way; yay and paru are how you reach it.
  MONDOO_INSTALLER="aur"

  if [ -x "$(command -v yay)" ]; then
    mondoo_install() {
      yay -S "${MONDOO_PKG_NAME}"
    }
    mondoo_update() { mondoo_install "$@"; }

  elif [ -x "$(command -v paru)" ]; then
    mondoo_install() {
      paru -S "${MONDOO_PKG_NAME}"
    }
    mondoo_update() { mondoo_install "$@"; }

  else
    mondoo_install() {
      red "Mondoo uses yay or paru to install on AUR, but we could not find either command in your path (\$PATH)."
      echo "You can install the ${MONDOO_PRODUCT_NAME} package manually from AUR, or use one of the above installers directly."
      fail
    }
    mondoo_update() { mondoo_install "$@"; }
  fi
}

# RHEL installer
# --------------

configure_rhel_installer() {
  # yum where it exists. Mageia ships only dnf and Azure Linux only tdnf; both
  # read /etc/yum.repos.d and take the same install and update arguments.
  RPM_TOOL=""
  for _tool in yum dnf tdnf; do
    if [ -x "$(command -v "$_tool")" ]; then
      RPM_TOOL="$_tool"
      break
    fi
  done

  if [ -n "$RPM_TOOL" ]; then
    MONDOO_INSTALLER="$RPM_TOOL"
    mondoo_install() {
      if [ "${MONDOO_CHANNEL}" = "preview" ]; then
        # The signing key is the same one the repository would have configured;
        # only the distribution stream differs by channel, not the signature.
        sudo_cmd rpm --import https://releases.mondoo.com/rpm/pubkey.gpg

        purple_bold "\n* Fetching ${MONDOO_PRODUCT_NAME} from the ${MONDOO_CHANNEL} channel"
        fetch_channel_packages rpm
        purple_bold "\n* Installing ${MONDOO_PRODUCT_NAME} ${MONDOO_LATEST_VERSION}"
        # shellcheck disable=SC2086 # the package list is intentionally split
        sudo_cmd "$RPM_TOOL" install -y ${MONDOO_CHANNEL_PACKAGES}
        cleanup_channel_packages
        return
      fi

      purple_bold "\n* Configuring YUM sources for Mondoo at /etc/yum.repos.d/mondoo.repo"
      sudo_cmd tee /etc/yum.repos.d/mondoo.repo <<EOL
[mondoo]
name=Mondoo Repository
baseurl=https://releases.mondoo.com/rpm/\$basearch
enabled=1
gpgcheck=1
gpgkey=https://releases.mondoo.com/rpm/pubkey.gpg
metadata_expire=21600
EOL

      purple_bold "\n* Installing ${MONDOO_PRODUCT_NAME}"
      sudo_cmd "$RPM_TOOL" install -y ${MONDOO_PKG_NAME}
    }

    mondoo_update() {
      sudo_cmd "$RPM_TOOL" update -y ${MONDOO_PKG_NAME}
    }

  else
    MONDOO_INSTALLER="yum"
    mondoo_install() {
      red "Mondoo uses YUM to install on Red Hat Linux, but we could not find the 'yum', 'dnf' or 'tdnf' command in your path (\$PATH)."
      fail
    }
    mondoo_update() { mondoo_install "$@"; }

  fi
}

# Debian installer
# ----------------

configure_debian_installer() {
  if [ -x "$(command -v apt-get)" ]; then
    MONDOO_INSTALLER="apt"

    # Scripts use apt-get: apt warns on stderr that its command line is not
    # stable, and cron mails that. The options keep two defaults apt has and
    # apt-get lacks: wait for a busy dpkg lock (unattended-upgrades) instead of
    # failing, and do not leave the downloaded packages in the cache. Versions
    # of apt that do not know an option ignore it.
    apt_get() {
      sudo_cmd apt-get -o DPkg::Lock::Timeout=120 -o APT::Keep-Downloaded-Packages=false "$@"
    }

    apt_update() {
        APT_VERSION=$(dpkg-query --show --showformat '${Version}' apt)
        # apt 1.1 added both the signed-by option and deb822 .sources files
        if dpkg --compare-versions "${APT_VERSION}" lt 1.1;
        then
          purple_bold "\n* Configuring APT package sources for Mondoo at /etc/apt/sources.list.d/mondoo.list"
          curl -A "${UserAgent}" --retry 3 --retry-delay 10 -sSL https://releases.mondoo.com/debian/pubkey.gpg | sudo_cmd apt-key add -
          echo "deb https://releases.mondoo.com/debian/ stable main" | sudo_cmd tee /etc/apt/sources.list.d/mondoo.list
        else
          purple_bold "\n* Configuring APT package sources for Mondoo at /etc/apt/sources.list.d/mondoo.sources"
          KEYRING_PATH="/usr/share/keyrings/mondoo-archive-keyring.gpg"
          curl -A "${UserAgent}" --retry 3 --retry-delay 10 -sSL https://releases.mondoo.com/debian/pubkey.gpg | sudo_cmd gpg --dearmor --yes --output "${KEYRING_PATH}"
          sudo_cmd chmod 0644 "${KEYRING_PATH}"
          printf 'Types: deb\nURIs: https://releases.mondoo.com/debian/\nSuites: stable\nComponents: main\nSigned-By: %s\n' "${KEYRING_PATH}" | sudo_cmd tee /etc/apt/sources.list.d/mondoo.sources > /dev/null
          # Remove the one-line source written by earlier versions of this script
          sudo_cmd rm -f /etc/apt/sources.list.d/mondoo.list
        fi
    }

    mondoo_install() {
      if [ "${MONDOO_CHANNEL}" = "preview" ]; then
        purple_bold "\n* Installing prerequisites for Debian"
        apt_get update -y
        apt_get install -y ca-certificates curl

        purple_bold "\n* Fetching ${MONDOO_PRODUCT_NAME} from the ${MONDOO_CHANNEL} channel"
        fetch_channel_packages deb
        purple_bold "\n* Installing ${MONDOO_PRODUCT_NAME} ${MONDOO_LATEST_VERSION}"
        # apt-get, not dpkg: given the files it resolves them against each other,
        # where `dpkg -i` would need them in dependency order and would still
        # fail on anything they need from the distribution.
        # shellcheck disable=SC2086 # the package list is intentionally split
        TERM=dumb apt_get install -y ${MONDOO_CHANNEL_PACKAGES}
        cleanup_channel_packages
        return
      fi

      purple_bold "\n* Installing prerequisites for Debian"
      apt_get update -y
      apt_get install -y apt-transport-https ca-certificates gnupg curl
      apt_update

      purple_bold "\n* Installing ${MONDOO_PRODUCT_NAME}"
      apt_get update -y && TERM=dumb apt_get install -y ${MONDOO_PKG_NAME}
    }

    mondoo_update() {
      # Always update GPG Key & Apt Source for Freshness
      apt_update
      apt_get update -y && TERM=dumb apt_get --only-upgrade install -y ${MONDOO_PKG_NAME}
    }

  else
    MONDOO_INSTALLER="apt"
    mondoo_install() {
      red "Mondoo uses APT to install on Debian Linux, but we could not find the 'apt-get' command in your path (\$PATH)."
      fail
    }
    mondoo_update() { mondoo_install "$@"; }

  fi
}

# SUSE installer
# --------------

configure_suse_installer() {
  if [ -x "$(command -v zypper)" ]; then
    MONDOO_INSTALLER="zypper"
    mondoo_install() {
      if [ "${MONDOO_CHANNEL}" = "preview" ]; then
        sudo_cmd rpm --import https://releases.mondoo.com/rpm/pubkey.gpg

        purple_bold "\n* Fetching ${MONDOO_PRODUCT_NAME} from the ${MONDOO_CHANNEL} channel"
        fetch_channel_packages rpm
        purple_bold "\n* Installing ${MONDOO_PRODUCT_NAME} ${MONDOO_LATEST_VERSION}"
        # shellcheck disable=SC2086 # the package list is intentionally split
        sudo_cmd zypper -n install ${MONDOO_CHANNEL_PACKAGES}
        cleanup_channel_packages
        return
      fi

      purple_bold "\n* Configuring ZYPPER sources for Mondoo at /etc/zypp/repos.d/mondoo.repo"
      curl -A "${UserAgent}" --retry 3 --retry-delay 10 -sSL https://releases.mondoo.com/rpm/mondoo.repo | sudo_cmd tee /etc/zypp/repos.d/mondoo.repo
      # zypper does not recognize the gpg key reference from mondoo.repo properly, therefore we need to add this here manually
      sudo_cmd rpm --import https://releases.mondoo.com/rpm/pubkey.gpg
      sudo_cmd zypper refresh


      purple_bold "\n* Installing ${MONDOO_PRODUCT_NAME}"
      sudo_cmd zypper -n install ${MONDOO_PKG_NAME}
    }

    mondoo_update() {
      sudo_cmd zypper -n update ${MONDOO_PKG_NAME}
    }

  else
    MONDOO_INSTALLER="zypper"
    mondoo_install() {
      red "Mondoo uses ZYPPER to install on SUSE Linux, but we could not find the 'zypper' command in your path (\$PATH)."
      fail
    }
    mondoo_update() { mondoo_install "$@"; }

  fi
}

# CloudShell installer
# --------------

configure_cloudshell_installer() {
  MONDOO_INSTALLER="tar"
  mondoo_install() {
    install_dir="$HOME/.local/bin"
    purple_bold "\n* Installing ${MONDOO_PRODUCT_NAME} to $install_dir"
    mkdir -p "$install_dir"
    (cd "${install_dir}" || exit 1; install_portable)
    PATH="$PATH:$install_dir"
  }

  mondoo_update() {
    mondoo_install
  }

}

# Post-install actions
# --------------------

MONDOO_STATUS_TIMEOUT='10'
MONDOO_STATUS_GRACE='3'

# Runs 'cnspec status' with a hard time limit. Exits 0 (registered), 1 (not
# registered) or 2 (no answer in time).
_bounded_status_probe() {
  ${MONDOO_BINARY_PATH} status >/dev/null 2>&1 &
  _status_pid=$!
  _elapsed=0
  while kill -0 "$_status_pid" 2>/dev/null; do
    if [ "$_elapsed" -ge "$MONDOO_STATUS_TIMEOUT" ]; then
      kill -s TERM "$_status_pid" 2>/dev/null
      _waited=0
      while kill -0 "$_status_pid" 2>/dev/null; do
        # Outlived SIGKILL, so it is stuck in an uninterruptible syscall.
        # Waiting on a process that cannot die is what hung the installer.
        if [ "$_waited" -ge "$((MONDOO_STATUS_GRACE * 2))" ]; then
          return 2
        fi
        if [ "$_waited" -eq "$MONDOO_STATUS_GRACE" ]; then
          kill -s KILL "$_status_pid" 2>/dev/null
        fi
        sleep 1
        _waited=$((_waited + 1))
      done
      wait "$_status_pid" 2>/dev/null
      return 2
    fi
    sleep 1
    _elapsed=$((_elapsed + 1))
  done
  # Normalized, so 2 always means "timed out" and never a cnspec exit code.
  if wait "$_status_pid"; then
    return 0
  fi
  return 1
}

# Sets MONDOO_IS_REGISTERED to true, false, or unknown. "unknown" means the
# check timed out, which is not the same as "not registered".
detect_mondoo_registered() {
  # The probe owns the background job inside a subshell with stderr discarded,
  # so the shell's own job notices ("... Killed ...") cannot land in the output.
  _probe_rc=0
  ( _bounded_status_probe ) 2>/dev/null || _probe_rc=$?
  case "$_probe_rc" in
    0) MONDOO_IS_REGISTERED=true ;;
    1) MONDOO_IS_REGISTERED=false ;;
    *) MONDOO_IS_REGISTERED=unknown ;;
  esac
}

configure_token() {
  if [ -z "${MONDOO_REGISTRATION_TOKEN}" ]; then
    printf '\n* No registration token provided, skipping Mondoo Platform authentication.\n'
    return
  fi

  if [ "$OS" = "macOS" ]; then
    remove_unreadable_macos_user_config "$HOME/.config/mondoo/mondoo.yml"
  fi

  detect_mondoo_registered

  if [ "$MONDOO_IS_REGISTERED" = true ]; then
    purple_bold "\n* ${MONDOO_PRODUCT_NAME} is already logged-in. Skipping login"
    purple_bold "(you can manually run '${MONDOO_BINARY} login' to re-authenticate)."
    purple_bold "To re-register with a new space, please remove your Mondoo config file first."
    config_path="$HOME/.config/mondoo"
    if [ "$MONDOO_SERVICE" = "enable" ]; then
      if [ "$OS" = "macOS" ]; then
        if [ "$MONDOO_INSTALLER" != "brew" ]; then
          install_macos_service_config "$config_path/mondoo.yml"
        fi
      elif [ ! -f /etc/opt/mondoo/mondoo.yml ] && [ -f "$config_path/mondoo.yml" ]; then
        sudo_cmd mkdir -p /etc/opt/mondoo
        sudo_cmd cp "$config_path/mondoo.yml" /etc/opt/mondoo/mondoo.yml
        sudo_cmd chmod 0600 /etc/opt/mondoo/mondoo.yml
      fi
    fi
    return
  fi

  if [ "$OS" = "macOS" ]; then
    configure_macos_token
  else
    configure_linux_token
  fi

  detect_mondoo_registered
  if [ "$MONDOO_IS_REGISTERED" = true ]; then
    purple_bold "\n* ${MONDOO_PRODUCT_NAME} was successfully registered."
  elif [ "$MONDOO_IS_REGISTERED" = unknown ]; then
    red "\n* Could not verify the registration of ${MONDOO_PRODUCT_NAME} within ${MONDOO_STATUS_TIMEOUT}s ('${MONDOO_BINARY} status' did not respond). Continuing - run '${MONDOO_BINARY} status' to check manually."
  else
    red "\n* Failed to register ${MONDOO_PRODUCT_NAME}. Please reach out in the Mondoo Community GitHub Discussions - https://github.com/orgs/mondoohq/discussions."
    fail
  fi
}

run_login_cmd() {
  # Build and execute the login command using positional parameters
  # (POSIX-compatible, no arrays or eval needed). Pass "nosudo" as the second
  # argument to run it as the invoking user instead of through sudo, for a
  # config that lives in that user's home directory.
  config_dir_path="$1"
  config_file_path="${config_dir_path}/mondoo.yml"
  login_as="${2:-sudo}"
  set -- "${MONDOO_BINARY_PATH}" login \
    --config "$config_file_path" \
    --token "$MONDOO_REGISTRATION_TOKEN" \
    --timer "$TIMER" --splay "$SPLAY"

  # Add --annotation option if set
  if [ -n "$ANNOTATION" ]; then
    set -- "$@" --annotation "$ANNOTATION"
  fi

  # Add --name option if set
  if [ -n "$NAME" ]; then
    set -- "$@" --name "$NAME"
  fi

  # Resolve updates URL: -U takes priority, then deprecated -p, then auto-detect.
  # NOTE: On-premise builds replace "releases.mondoo.com" and "install.mondoo.com"
  # throughout this file. The _standard_host check is deliberately split so the
  # replacement does NOT match it. This lets the case fall through to set the
  # URL for on-premise.
  if [ -z "$UPDATES_URL" ] && [ -n "$PROVIDERS_URL" ]; then
    UPDATES_URL="$PROVIDERS_URL"
  fi
  RELEASES_URL="https://releases.mondoo.com"
  INSTALL_URL="https://install.mondoo.com"
  _standard_host="releases.mondoo"".com"
  _standard_install_host="install.mondoo"".com"
  if [ -z "$UPDATES_URL" ]; then
    # Prefer the install service host: it serves the binary manifest natively
    # at /package/<name>/latest.json with ?channel= support and redirects
    # /providers/* to the release bucket. The check tests the host that is
    # actually used, so a rewriter that misses install.mondoo.com can never
    # leak the public host into a client config; it falls back to the release
    # bucket host, the pre-existing behavior. cnspec v13 self-update looks for
    # <updates_url>/cnspec/latest.json, which the install service does not
    # serve -- v13 fleets update through the OS package repos configured
    # above, so only the (already non-functional on-premise) v13 self-update
    # check loses out.
    case "$INSTALL_URL" in
      *"$_standard_install_host"*)
        case "$RELEASES_URL" in
          *"$_standard_host"*) ;;
          *)
            lightblue_bold "\n* Overriding updates URL"
            UPDATES_URL="${RELEASES_URL}"
            ;;
        esac
        ;;
      *)
        lightblue_bold "\n* Overriding updates URL"
        UPDATES_URL="${INSTALL_URL}"
        ;;
    esac
  fi

  # Add --updates-url option if set
  if [ -n "$UPDATES_URL" ]; then
    set -- "$@" --updates-url "$UPDATES_URL"
  fi

  # Add --api-proxy if set via flag or auto-detected from environment
  if [ -z "$API_PROXY" ]; then
    API_PROXY="${https_proxy:-${HTTPS_PROXY:-}}"
  fi
  if [ -n "$API_PROXY" ]; then
    set -- "$@" --api-proxy "$API_PROXY"
  fi

  # Override the API endpoint from the registration token, e.g. for hosts that
  # only reach the platform through an internal hostname
  if [ -n "$API_ENDPOINT" ]; then
    set -- "$@" --api-endpoint "$API_ENDPOINT"
  fi

  if [ "$login_as" != "nosudo" ]; then
    set -- sudo_cmd "$@"
  fi

  "$@"
}

configure_macos_token() {
  purple_bold "\n* Authenticate with Mondoo Platform"
  config_path="$HOME/.config/mondoo"
  mkdir -p "$config_path"

  # The config lives in the user's home directory, so the user writes it.
  # Under sudo it would be owned by root, and the 'cnspec status' check
  # that follows (run as the user) could not read it.
  run_login_cmd "$config_path" nosudo

  # Homebrew installs get no service (see service()), so nothing reads the
  # system config there.
  if [ "$MONDOO_SERVICE" = "enable" ] && [ "$MONDOO_INSTALLER" != "brew" ]; then
    install_macos_service_config "$config_path/mondoo.yml"
  fi
}

# Copies the user's config to where the launchd service reads it. Create the
# directory rather than trusting the package for it.
install_macos_service_config() {
  sudo_cmd mkdir -p /Library/Mondoo/etc
  sudo_cmd cp "$1" /Library/Mondoo/etc/mondoo.yml
  sudo_cmd chmod 0600 /Library/Mondoo/etc/mondoo.yml
}

# Earlier versions of this script ran 'cnspec login' through sudo, which left
# the user's own config owned by root: unreadable to the user, so every later
# run reported the registration as failed. Remove it so the login below writes
# a fresh one the user owns.
#
# This deliberately runs without sudo. The path is in a directory the user
# controls, so any privileged chown, copy or read of it can be pointed at a
# root file through a symlink or hardlink. Removing a directory entry needs
# only write access to the directory, and touches nothing outside it.
remove_unreadable_macos_user_config() {
  if [ "$MONDOO_EUID" = "0" ] || [ ! -e "$1" ]; then
    return
  fi
  if [ -r "$1" ] && [ -w "$1" ]; then
    return
  fi
  if rm -f "$1" 2>/dev/null; then
    purple "  Removed $1, which you could not read (left by an earlier install). Registering again."
  else
    red "\n* $1 is not readable by you and could not be removed. Remove it, then run this script again."
  fi
}

configure_linux_token() {
  purple_bold "\n* Authenticate with Mondoo Platform"
  config_path="/etc/opt/mondoo"
  sudo_cmd mkdir -p "$config_path"

  run_login_cmd "$config_path"

  if [ "$(cat /proc/1/comm)" = "init" ]; then
    purple_bold "\n* Restart upstart service"
    sudo_cmd stop mondoo || true
    sudo_cmd start mondoo || true
  elif [ "$(cat /proc/1/comm)" = "systemd" ]; then
    purple_bold "\n* Restart systemd service"
    sudo_cmd systemctl restart cnspec.service
  else
    red "\nWe could not detect your process supervisor. If ${MONDOO_PRODUCT_NAME} is running as a service, you will need to restart it manually."
  fi
}

postinstall_check() {
  detect_mondoo
  if [ "$MONDOO_INSTALLED" = false ]; then
    red "${MONDOO_PRODUCT_NAME} installation failed (can't find the ${MONDOO_BINARY} binary)."
    fail
  fi

  echo "${MONDOO_PRODUCT_NAME} installation completed."
}

# Service config action
# ---------------------

service() {
  if [ "$OS" = "macOS" ] && [ "$MONDOO_INSTALLER" = "brew" ]; then
    # The service is a root launchd job. Homebrew's cnspec lives in a prefix
    # the user owns, so pointing a root job at it would let anything running
    # as that user replace the binary and run code as root. Use the pkg for
    # the service.
    purple "  ${MONDOO_PRODUCT_NAME} was installed with Homebrew. No service was created:"
    purple "  the service runs as root and must not run a binary the user can replace."
    purple "  For the service, reinstall with the pkg: brew uninstall ${MONDOO_PKG_NAME}, then rerun with -i pkg -s enable."
  elif [ "$OS" = "macOS" ]; then
    purple_bold "\n* Enable and start the mondoo service"
    # Remove old launchd plists
    sudo_cmd launchctl bootout system/com.mondoo.client
    sudo_cmd rm -f /Library/LaunchDaemons/com.mondoo.client.plist

    # Create the new launchd Mondoo service to run cnspec every hour
    sudo_cmd tee /Library/LaunchDaemons/com.mondoo.client.plist >/dev/null <<EOL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
        <key>Label</key>
        <string>com.mondoo.client</string>
        <key>ProgramArguments</key>
        <array>
                <string>/Library/Mondoo/bin/cnspec</string>
                <string>serve</string>
                <string>--config</string>
                <string>/Library/Mondoo/etc/mondoo.yml</string>
        </array>
        <key>RunAtLoad</key>
        <true/>
        <key>StandardOutPath</key>
        <string>/var/log/mondoo.log</string>
        <key>StandardErrorPath</key>
        <string>/var/log/mondoo.log</string>
</dict>
</plist>
EOL

    sleep 5
    sudo_cmd launchctl bootstrap system /Library/LaunchDaemons/com.mondoo.client.plist
    sudo_cmd launchctl start com.mondoo.client
  elif [ "$OS" = "Arch" ]; then
    purple_bold "\n* Enable and start the mondoo service"
    sudo_cmd systemctl enable mondoo.service
    sudo_cmd systemctl restart mondoo.service
    sudo_cmd systemctl daemon-reload
  else
    purple_bold "\n* Enable and start the cnspec service"
    sudo_cmd systemctl enable cnspec.service
    sudo_cmd systemctl restart cnspec.service
    sudo_cmd systemctl daemon-reload
  fi
}

# Service hardening config action
# -------------------------------

# The cnspec deb and rpm packages ship hardened systemd settings for the cnspec
# service (memory and CPU limits and a few hardening options) in a directory
# systemd does not read. They take effect once the file is copied into the
# service's drop-in directory: -H enable makes that copy, -H disable removes it.
#
# Only daemon-reload is run here. The service is restarted by the steps that
# follow in finalize_setup, which is when the change is picked up.
hardening() {
  hardening_src="/usr/share/cnspec/systemd/hardening.conf"
  hardening_dir="/etc/systemd/system/cnspec.service.d"
  hardening_dst="${hardening_dir}/50-cnspec-hardening.conf"

  if [ "$(cat /proc/1/comm 2>/dev/null)" != "systemd" ]; then
    red "\nThe -H option is only supported on Linux with systemd."
    fail
  fi

  if [ "$MONDOO_HARDENING" = "enable" ]; then
    if [ ! -f "$hardening_src" ]; then
      red "\nWe could not find the hardened systemd settings at ${hardening_src}."
      red "-H enable needs cnspec 14.12.0 or newer, installed from the deb or rpm package."
      fail
    fi

    purple_bold "\n* Enable the hardened systemd settings for the cnspec service"
    if ! { sudo_cmd mkdir -p "$hardening_dir" &&
      sudo_cmd cp "$hardening_src" "$hardening_dst" &&
      sudo_cmd chmod 0644 "$hardening_dst" &&
      sudo_cmd systemctl daemon-reload; }; then
      red "\nFailed to enable the hardened systemd settings for the cnspec service."
      fail
    fi
  else
    purple_bold "\n* Disable the hardened systemd settings for the cnspec service"
    # Only our own file is removed; other drop-ins in the directory are not ours
    if ! { sudo_cmd rm -f "$hardening_dst" && sudo_cmd systemctl daemon-reload; }; then
      red "\nFailed to disable the hardened systemd settings for the cnspec service."
      fail
    fi
  fi
}

# Auto updater config action
# --------------------------

autoupdater() {
  purple_bold "\n* Enable and start the mondoo auto updater service"

  # The scheduled run starts from a clean environment, so the proxy has to be
  # written into the job itself or the updater can never reach releases.mondoo.com.
  #
  # It goes in as an environment variable, not as an -x argument. The updater
  # is this same script, so it picks the value up through apply_proxy_env
  # either way -- but an argument is visible to every user on the machine in
  # `ps` output and in launchd's job listing, and a proxy URL may carry
  # credentials. The environment reaches the same place without publishing it.
  _updater_proxy_plist=""
  _updater_proxy_env=""
  if [ -n "$API_PROXY" ]; then
    _updater_proxy_plist="$(printf '                <key>https_proxy</key>\n                <string>%s</string>\n                <key>HTTPS_PROXY</key>\n                <string>%s</string>\n                <key>http_proxy</key>\n                <string>%s</string>\n                <key>HTTP_PROXY</key>\n                <string>%s</string>' "$API_PROXY" "$API_PROXY" "$API_PROXY" "$API_PROXY")"
    _updater_proxy_env="export https_proxy='${API_PROXY}' HTTPS_PROXY='${API_PROXY}' http_proxy='${API_PROXY}' HTTP_PROXY='${API_PROXY}'"
  fi

  if [ "$OS" = "macOS" ] && [ "$MONDOO_INSTALLER" = "brew" ]; then
    # The launchd job below re-runs this script as root with '-i pkg'. On a
    # Homebrew install that cannot work: there is no /Library/Mondoo/bin to
    # put the script in, brew refuses to run as root, and switching to pkg
    # would leave a second cnspec next to Homebrew's. Homebrew keeps it
    # current instead. A job left behind by an earlier run of this script is
    # just as broken, so take it down.
    if [ -f /Library/LaunchDaemons/com.mondoo.autoupdater.plist ]; then
      sudo_cmd launchctl bootout system/com.mondoo.autoupdater
      sudo_cmd rm -f /Library/LaunchDaemons/com.mondoo.autoupdater.plist
    fi
    purple "  ${MONDOO_PRODUCT_NAME} was installed with Homebrew, which keeps it up to date."
    purple "  No auto updater service was created. Update with: brew upgrade ${MONDOO_BREW_FORMULA}"
  elif [ "$OS" = "macOS" ]; then
     ## Remove old launchd plists
    sudo_cmd launchctl bootout system/com.mondoo.autoupdater
    sudo_cmd rm -f /Library/LaunchDaemons/com.mondoo.autoupdater.plist

    sudo_cmd curl -sSL https://install.mondoo.com/sh -o /tmp/mondoo-updater.sh
    sudo_cmd mkdir -p /Library/Mondoo/bin
    sudo_cmd cp /tmp/mondoo-updater.sh /Library/Mondoo/bin/mondoo-updater.sh
    sudo_cmd chmod a+x /Library/Mondoo/bin/mondoo-updater.sh

    sudo_cmd tee /Library/LaunchDaemons/com.mondoo.autoupdater.plist >/dev/null <<EOL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
        <key>Label</key>
        <string>com.mondoo.autoupdater</string>
        <key>EnvironmentVariables</key>
        <dict>
                <key>PATH</key>
                <string>/bin:/usr/bin:/usr/local/bin</string>
                <key>MONDOO_UPDATE_ONLY</key>
                <string>true</string>
${_updater_proxy_plist}
        </dict>
        <key>ProgramArguments</key>
        <array>
                <string>/Library/Mondoo/bin/mondoo-updater.sh</string>
                <string>-i</string>
                <string>pkg</string>
                <string>-s</string>
                <string>enable</string>
        </array>
        <key>StartInterval</key>
        <integer>86400</integer>
        <key>StandardOutPath</key>
        <string>/var/log/mondoo-updater.log</string>
        <key>StandardErrorPath</key>
        <string>/var/log/mondoo-updater.log</string>
</dict>
</plist>
EOL
    # CIS "Ensure access to all logfiles has been configured" requires 0640 or stricter
    sudo_cmd touch /var/log/mondoo-updater.log
    sudo_cmd chmod 0640 /var/log/mondoo-updater.log
    sleep 5
    sudo_cmd launchctl load /Library/LaunchDaemons/com.mondoo.autoupdater.plist
    sudo_cmd launchctl start /Library/LaunchDaemons/com.mondoo.autoupdater.plist
  elif [ "$OS" = "RedHat" ] || [ "$OS" = "Debian" ] || [ "$OS" = "Suse" ]; then
    sudo_cmd tee /etc/cron.weekly/mondoo-update >/dev/null <<EOL
#!/bin/sh
# Update only. The install script does a full install when cnspec is missing,
# which would bring back a removed package.
command -v /usr/bin/cnspec >/dev/null || exit 0
${_updater_proxy_env}
date > /var/log/mondoo-updater.log
curl -sSL https://install.mondoo.com/sh | bash -s -- -s enable >> /var/log/mondoo-updater.log
# Re-assert last so the log ends every run compliant, whatever happened above
chmod 0640 /var/log/mondoo-updater.log
EOL
    # 700, not a+x: tee creates the file 0644 and the proxy URL written above
    # may carry credentials. run-parts executes cron.weekly as root, so nothing
    # needs to read it but root.
    sudo_cmd chmod 700 /etc/cron.weekly/mondoo-update
    # CIS "Ensure access to all logfiles has been configured" requires 0640 or stricter
    sudo_cmd touch /var/log/mondoo-updater.log
    sudo_cmd chmod 0640 /var/log/mondoo-updater.log
  fi
}

finalize_setup() {

  # Turn the service hardening on or off. This comes first so that the service
  # restarts done by the steps below already use the new settings, and so that
  # a host that cannot be hardened stops here, before it is registered.
  if [ -n "$MONDOO_HARDENING" ]; then
    hardening
  fi

  # Authenticate with Mondoo platform if a registration token is provided
  configure_token

  # Enable Service
  if [ "$MONDOO_SERVICE" = "enable" ]; then
    service
  fi

  # Enable Mondoo auto updater
  if [ "$MONDOO_AUTOUPDATER" = "enable" ]; then
    autoupdater
  fi

  # Self-heal: older installs created /var/log/mondoo-updater.log with the
  # default umask (0644), failing the CIS "Ensure access to all logfiles has
  # been configured" control (0640 or stricter). The weekly auto-update
  # re-runs this script with "-s enable" only, so repair the mode here —
  # autoupdater() is never reached on that path.
  if [ -f /var/log/mondoo-updater.log ]; then
    sudo_cmd chmod 0640 /var/log/mondoo-updater.log
  fi

  # Display final message
  purple_bold "\n${MONDOO_PRODUCT_NAME} is ready to go!"

  # Only closing hints follow: satisfy the EXIT trap now so nothing below can
  # report a completed install as failed.
  _exit_ok=true

  # Deprecated: Only relevant for installing the mondoo package, warn the user to login. Do not warn open source users.
  if [ "$MONDOO_PRODUCT_NAME" = "mondoo package for mql and cnspec" ]; then
    # configure_token already answered this when a token was provided
    if [ -z "$MONDOO_IS_REGISTERED" ]; then
      detect_mondoo_registered
    fi
    if [ "$MONDOO_IS_REGISTERED" = false ]; then
      echo
      lightblue_bold "Your journey is only beginning! Register this asset with Mondoo to gain access to policies, reports, and more features."
      lightblue_bold "To learn more, go to: "
      echo
      lightblue_bold "https://mondoo.com/docs/cnspec/cnspec-adv-install/registration/"
      echo
    else
      echo
      lightblue_bold "  Run 'cnspec scan local' to scan localhost, or learn more in our\n  quick start docs: https://mondoo.com/docs/"
      echo
    fi
  else
    echo
    lightblue_bold "Run the following command to scan this system:"
    echo
    printf '%s scan\n' "${MONDOO_BINARY}"
    echo
    lightblue_bold "Learn more in our quick start guides: https://mondoo.com/docs/"
    echo
  fi
}

# Determine which OS installer we are going to use
if [ "$OS" = "macOS" ]; then
  configure_macos_installer

elif [ "$OS" = "Arch" ]; then
  configure_archlinux_installer

elif [ "$OS" = "RedHat" ]; then
  configure_rhel_installer

elif [ "$OS" = "Debian" ]; then
  configure_debian_installer

elif [ "$OS" = "Suse" ]; then
  configure_suse_installer

elif [ "$OS" = "CloudShell" ]; then
  configure_cloudshell_installer

else
  purple "Your operating system is not yet supported by this installer."
  fail
fi

# Channel support
# ---------------

# Only some install methods resolve a version from the channel pointer
# documents. `pkg` and `tar` call detect_latest_version and read latest.json or
# preview.json; the package managers install whatever their repository serves,
# and those repositories carry stable builds only.
#
# The flag is validated at parse time, so asking for an unsupported channel
# looks accepted. Say plainly that it is being ignored rather than installing
# stable under a preview request.
#
# Listed as the installers that DO support it, so a new installer warns by
# default instead of silently ignoring the setting. Add an installer here when
# it learns to resolve a version from the channel pointer documents, i.e. when
# it starts calling detect_latest_version.
CHANNEL_AWARE_INSTALLERS="pkg tar apt yum dnf tdnf zypper"

warn_if_channel_unsupported() {
  [ "${MONDOO_CHANNEL}" = "preview" ] || return 0

  for _aware in ${CHANNEL_AWARE_INSTALLERS}; do
    [ "${MONDOO_INSTALLER}" = "${_aware}" ] && return 0
  done

  red "\n! The ${MONDOO_CHANNEL} channel is not available via ${MONDOO_INSTALLER}."
  purple "  ${MONDOO_INSTALLER} installs from a package repository, which carries stable releases only."
  purple "  Installing the stable release instead."
  purple "  To run a preview build, install the portable archive or use a container image."

  # The warning is not fatal: the install continues on the stable channel.
  # Explicit so the function does not inherit the exit status of the last
  # purple call.
  return 0
}

warn_if_channel_unsupported

# Mondoo installation / update
# ----------------------------

if [ $MONDOO_INSTALLED = true ]; then
  purple_bold "\n* ${MONDOO_PRODUCT_NAME} is already installed. Updating Mondoo..."
  mondoo_update "$@";
  finalize_setup
  _exit_ok=true
  exit 0
fi

# Set by the macOS auto updater job. A job that outlives cnspec must not bring
# back the removed package.
if [ "${MONDOO_UPDATE_ONLY:-}" = "true" ]; then
  purple_bold "\n* ${MONDOO_BINARY} is not installed, nothing to update."
  _exit_ok=true
  exit 0
fi

# Every configure_*_installer names its method, whether or not the command to
# run it is installed, so reaching this empty means one of them did not -- a new
# one that forgot, not a machine without a package manager. That case has its own
# message inside mondoo_install. This is the genuine "we do not know" and says so.
#
# It used to fire for a machine without a package manager too, because the
# configurators blanked the variable to mean "cannot install". That is what made
# the message wrong, and what #607 was reported as.
if [ -z "${MONDOO_INSTALLER}" ]; then
  red "Cannot determine which installer to use. Exiting."
  fail
fi

purple_bold "\n* Installing ${MONDOO_PRODUCT_NAME} via $MONDOO_INSTALLER"
mondoo_install

postinstall_check
finalize_setup
_exit_ok=true
