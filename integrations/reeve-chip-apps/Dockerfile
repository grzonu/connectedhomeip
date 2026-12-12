# syntax=docker/dockerfile:1.7

# CHIP example apps run by Reeve's Matter e2e suites, laid out as in
# connectedhomeip/chip-cert-bins (/root/apps/<binary>), for linux/amd64.
#
# Stages:
#   sdk      chip-build toolchain + source at COMMITHASH + bootstrap
#   apps     the built, stripped binaries (/apps) and the Ubuntu packages
#            their shared libraries come from (/deps/<binary>.packages)
#   runtime  the published image
#
# CI builds `apps` in several jobs (a subset of TARGETS each) and assembles
# `runtime` with --build-context apps=<merged outputs>. A local build of
# `runtime` builds every target in one go.

ARG CHIP_BUILD_IMAGE=ghcr.io/project-chip/chip-build:215
ARG RUNTIME_IMAGE=ubuntu:24.04

FROM ${CHIP_BUILD_IMAGE} AS sdk
SHELL ["/bin/bash", "-o", "pipefail", "-c"]
ARG REPOSITORY=https://github.com/grzonu/connectedhomeip.git
ARG COMMITHASH
WORKDIR /root/connectedhomeip
RUN test -n "${COMMITHASH}" || { echo "pass --build-arg COMMITHASH=<commit to build>" >&2; exit 1; } \
    && git init -q . \
    && git remote add origin "${REPOSITORY}" \
    && git fetch -q --depth 1 origin "${COMMITHASH}" \
    && git checkout -q FETCH_HEAD \
    && ./scripts/checkout_submodules.py --allow-changing-global-git-config --shallow --platform linux
RUN bash scripts/bootstrap.sh -p all,linux

FROM sdk AS apps-build
SHELL ["/bin/bash", "-c"]
ARG TARGETS="\
    chip-tool-ipv6only-platform-mdns-nfc-commission \
    all-clusters-ipv6only \
    all-devices-ipv6only \
    air-purifier-ipv6only \
    camera-clang-ipv6only \
    closure-ipv6only \
    electrical-protection-ipv6only \
    energy-gateway-ipv6only \
    evse-ipv6only \
    fabric-bridge-rpc-ipv6only \
    bridge-ipv6only \
    ota-requestor-ipv6only \
    lit-icd-ipv6only \
    lock-ipv6only \
    microwave-oven-ipv6only \
    rvc-ipv6only \
    thermostat-ipv6only \
    tv-app-ipv6only \
    water-heater-ipv6only"
RUN source scripts/activate.sh \
    && mkdir -p /out/apps /out/deps /out/ota \
    && for suffix in ${TARGETS}; do \
        target="linux-x64-${suffix}" \
        && scripts/build/build_examples.py --target "${target}" build \
        && find "out/${target}" -maxdepth 1 -type f -executable -exec mv -t /out/apps {} + \
        && rm -rf "out/${target}" \
        || exit 1; \
    done \
    && find /out/apps -type f -exec strip --strip-unneeded {} \;
RUN if [ -f /out/apps/chip-ota-requestor-app ]; then \
        source scripts/activate.sh \
        && v2_out=/tmp/ota-requestor-v2 \
        && v2_app="${v2_out}/linux-x64-ota-requestor-ipv6only/chip-ota-requestor-app" \
        && sed -i \
            -e 's/\(CHIP_DEVICE_CONFIG_DEVICE_SOFTWARE_VERSION\) 1$/\1 2/' \
            -e 's/\(CHIP_DEVICE_CONFIG_DEVICE_SOFTWARE_VERSION_STRING\) "1.0"$/\1 "2.0"/' \
            config/standalone/CHIPProjectConfig.h \
        && grep -q 'CHIP_DEVICE_CONFIG_DEVICE_SOFTWARE_VERSION 2$' config/standalone/CHIPProjectConfig.h \
        && grep -q 'CHIP_DEVICE_CONFIG_DEVICE_SOFTWARE_VERSION_STRING "2.0"$' config/standalone/CHIPProjectConfig.h \
        && scripts/build/build_examples.py --target linux-x64-ota-requestor-ipv6only --out-prefix "${v2_out}" build \
        && git checkout -- config/standalone/CHIPProjectConfig.h \
        && strip --strip-unneeded "${v2_app}" \
        && ! cmp -s "${v2_app}" /out/apps/chip-ota-requestor-app \
        && ./src/app/ota_image_tool.py create -v 0xDEAD -p 0xBEEF -vn 2 -vs "2.0" -da sha256 \
            "${v2_app}" /out/ota/ota-requestor-app.ota \
        && ./src/app/ota_image_tool.py show /out/ota/ota-requestor-app.ota; \
    fi
RUN for app in /out/apps/*; do \
        libs="$(ldd "${app}")" \
        && if grep -F 'not found' <<<"${libs}"; then echo "${app} has unresolved libraries" >&2; exit 1; fi \
        && : > "/out/deps/$(basename "${app}").packages" \
        && for lib in $(awk '$2 == "=>" && $3 ~ /^\// {print $3}' <<<"${libs}"); do \
            real="$(realpath "${lib}")" \
            && pkg="$(dpkg -S "${real}" 2>/dev/null || dpkg -S "${real#/usr}" 2>/dev/null || dpkg -S "/usr${real}" 2>/dev/null)" \
            || { echo "${app} links ${lib}, which no Ubuntu package provides" >&2; exit 1; }; \
            echo "${pkg%%:*}" >> "/out/deps/$(basename "${app}").packages"; \
        done \
        && sort -u -o "/out/deps/$(basename "${app}").packages" "/out/deps/$(basename "${app}").packages" \
        || exit 1; \
    done

FROM scratch AS apps
COPY --from=apps-build /out/ /

FROM ${RUNTIME_IMAGE} AS runtime
SHELL ["/bin/bash", "-o", "pipefail", "-c"]
ENV TZ=Etc/UTC
COPY --from=apps /deps/ /tmp/deps/
RUN ln -snf /usr/share/zoneinfo/$TZ /etc/localtime \
    && echo $TZ > /etc/timezone \
    && apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        $(cat /tmp/deps/*.packages | sort -u) \
        avahi-daemon \
        avahi-utils \
        dbus \
        gstreamer1.0-plugins-base \
        gstreamer1.0-plugins-good \
        gstreamer1.0-plugins-ugly \
        iproute2 \
    && rm -rf /var/lib/apt/lists/* /tmp/deps
COPY --from=apps /apps/ /root/apps/
COPY --from=apps /ota/ /root/apps/
RUN for app in /root/apps/*; do \
        if ldd "${app}" | grep -F 'not found'; then echo "${app} has unresolved libraries" >&2; exit 1; fi; \
    done
WORKDIR /root
