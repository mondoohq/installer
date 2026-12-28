# Copyright Mondoo, Inc. 2025, 2026
# SPDX-License-Identifier: BUSL-1.1

FROM ubuntu:14.04 as ubuntu1404
RUN apt update -y && apt install -y curl
COPY install.sh /run/install.sh
RUN /run/install.sh
RUN cnspec version

FROM ubuntu:16.04 as ubuntu1604
RUN apt update -y && apt install -y curl
COPY install.sh /run/install.sh
RUN /run/install.sh
RUN cnspec version

FROM ubuntu:18.04 as ubuntu1804
RUN apt update -y && apt install -y curl
COPY install.sh /run/install.sh
RUN /run/install.sh
RUN cnspec version

FROM ubuntu:20.04 as ubuntu2004
RUN apt update -y && apt install -y curl
COPY install.sh /run/install.sh
RUN /run/install.sh
RUN cnspec version

FROM ubuntu:22.04 as ubuntu2204
RUN apt update -y && apt install -y curl
COPY install.sh /run/install.sh
# Run twice, so both the install and the upgrade path the weekly cron job takes
# are covered. Neither may leave apt's "stable CLI interface" warning on stderr,
# which cron would mail.
RUN set -e; \
    for run in install upgrade; do \
      /run/install.sh 2>/tmp/err || { cat /tmp/err; exit 1; }; \
      cat /tmp/err; \
      ! grep -q "stable CLI interface" /tmp/err \
        || { echo "FAIL: apt CLI warning on stderr during ${run}"; exit 1; }; \
    done
RUN cnspec version
