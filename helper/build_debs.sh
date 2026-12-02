#!/bin/bash
# Copyright Mondoo, Inc. 2025, 2026
# SPDX-License-Identifier: BUSL-1.1


PKG_NAME=mondoo
if [[ ${VERSION} == "" ]]; then
  echo "WARNING: Please define your version. Continuing with version 0.0.1"
  export VERSION=0.0.1
fi

# Debian requires pre-release versions to use '~' as the separator instead of
# '-' (e.g. 13.0.0~rc4 instead of 13.0.0-rc4) so that the pre-release version
# sorts below the final release in Debian version ordering.
DEB_VERSION=$(echo "$VERSION" | sed 's/-/~/')

echo "--------- Creating Debian Package ${PKG_NAME} ${DEB_VERSION} ---------"

# Create the package directory:
mkdir ${PKG_NAME}

### v9 no longer includes a helper script
# Copy in contents:
#mkdir -p ${PKG_NAME}/usr/bin
#cp mondoo.sh ${PKG_NAME}/usr/bin/mondoo

# Create Package Metadata (Control File):
# Installed-Size must be an integer number of KiB with no unit (Debian Policy
# 5.6.20). Strict parsers such as SUSE Manager / Uyuni reposync reject anything else.
mkdir ${PKG_NAME}/DEBIAN
cat > ${PKG_NAME}/DEBIAN/control <<EOF
Package: ${PKG_NAME}
Version: ${DEB_VERSION}
Section: utils
Priority: optional
Architecture: all
Maintainer: Mondoo <hello@mondoo.com>
Description: Mondoo Metapackage for cnspec and mql
Depends: cnspec (>= ${DEB_VERSION})
Conflicts: cnquery
Replaces: cnquery
Installed-Size: 1
EOF

# Build Package:
echo "Building..."
dpkg-deb -Zgzip --root-owner-group --build ${PKG_NAME}

if ! dpkg-deb -f ${PKG_NAME}.deb Installed-Size | grep -qE '^[0-9]+$'; then
  echo "ERROR: Installed-Size must be an integer number of KiB" >&2
  exit 1
fi

# Check the created Deb:
echo "Checking DPKG Contents:"
dpkg -c ${PKG_NAME}.deb
echo "Complete!"

# Create arch varieties for compatibility with Legacy Mondoo CLI
echo "Creating platform variants:"
mkdir packages
for arch in 386 amd64 arm64 armv6 armv7 ppc64le s390x; do
  # ex: mondoo_8.2.0_linux_amd64.deb
  echo "Creating Deb for ${arch}..."
  cp "${PKG_NAME}.deb" "packages/${PKG_NAME}_${VERSION}_linux_${arch}.deb"
done

# Clean up
rm -rf ${PKG_NAME}

# Test installation locally like this: sudo apt install ./packages/mondoo_0.0.1_linux_amd64.deb

echo "Debian Packaging Complete!  Upload packages/ to Releases & Repo!"
