#!/usr/bin/env bash
set -uo pipefail

IMAGE="${1:?usage: verify-image.sh <image>}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUMMARY="${GITHUB_STEP_SUMMARY:-/dev/null}"
READY_TIMEOUT=90
ENABLE_KEY=00112233445566778899aabbccddeeff
PASSCODE=20202021

BINARIES=(
    all-devices-app chip-air-purifier-app chip-all-clusters-app chip-bridge-app chip-camera-app
    chip-electrical-protection-app chip-energy-gateway-app chip-evse-app chip-lock-app
    chip-microwave-oven-app chip-ota-requestor-app chip-rvc-app chip-tool chip-tv-app closure-app
    fabric-bridge-app lit-icd-app matter-water-heater-app thermostat-app
)

declare -A APP_FLAGS=(
    [all-devices-app]="--device on-off-plug-in-unit:1 --device doorbell:2"
    [chip-camera-app]="--camera-test-videosrc --camera-test-audiosrc"
    [chip-energy-gateway-app]="--enable-key $ENABLE_KEY"
    [chip-evse-app]="--enable-key $ENABLE_KEY"
    [matter-water-heater-app]="--enable-key $ENABLE_KEY"
    [lit-icd-app]="--icdIdleModeDuration 5"
    [chip-ota-requestor-app]="--vendor-id 57005 --product-id 48879 --otaDownloadPath /tmp/ota-download --autoApplyImage"
)

failures=0
rows=()
record() {
    rows+=("| $1 | $2 | $3 |")
    if [ "$2" != "ok" ]; then failures=$((failures + 1)); fi
    printf '%-34s %-6s %s\n' "$1" "$2" "$3"
}

for app in "${BINARIES[@]}"; do
    if docker run --rm --entrypoint sh "$IMAGE" -c '
        f=/root/apps/'"$app"'
        [ -x "$f" ] || exit 2
        [ "$(head -c 4 "$f" | od -An -tx1 | tr -d " \n")" = 7f454c46 ] || exit 3
        [ "$(dd if="$f" bs=1 skip=18 count=2 2>/dev/null | od -An -tx1 | tr -d " \n")" = 3e00 ] || exit 4
    '; then
        record "binary $app" ok "x86-64 ELF"
    else
        record "binary $app" FAIL "missing, not executable, or not an x86-64 ELF (exit $?)"
    fi
done

port=5600
for app in "${BINARIES[@]}"; do
    [ "$app" = chip-tool ] && continue
    port=$((port + 1))
    discriminator=$((port - 5600))
    name="verify-$app"
    flags="${APP_FLAGS[$app]:-}"
    docker rm -f "$name" >/dev/null 2>&1
    unique_id="verify-$app"
    unique_id="${unique_id:0:32}"
    # shellcheck disable=SC2086
    if ! docker run -d --name "$name" --network host --entrypoint "/root/apps/$app" "$IMAGE" \
        $flags --discriminator "$discriminator" --passcode "$PASSCODE" --secured-device-port "$port" \
        --KVS "/tmp/kvs-$app" --unique-id "$unique_id" >/dev/null; then
        record "start $app" FAIL "docker run failed"
        continue
    fi
    ready=0
    unique_id_set=0
    deadline=$((SECONDS + READY_TIMEOUT))
    exec {log_fd}< <(docker logs --follow "$name" 2>&1)
    while remaining=$((deadline - SECONDS)); [ "$remaining" -gt 0 ] && IFS= read -r -t "$remaining" -u "$log_fd" line; do
        if [[ "$line" == *"chip-config/unique-id = \"$unique_id\""* ]]; then unique_id_set=1; fi
        if [[ "$line" == *"SetupQRCode: [MT:"* ]]; then ready=1; break; fi
    done
    if [ "$ready" -eq 1 ]; then
        record "start $app" ok "SetupQRCode printed (flags: ${flags:-none})"
    else
        record "start $app" FAIL "no SetupQRCode within ${READY_TIMEOUT}s"
        docker logs "$name" 2>&1 | tail -20
    fi
    if [ "$unique_id_set" -eq 1 ]; then
        record "unique-id $app" ok "--unique-id $unique_id stored before the QR code"
    else
        record "unique-id $app" FAIL "--unique-id $unique_id not stored"
    fi
    exec {log_fd}<&-
    docker rm -f "$name" >/dev/null 2>&1
done

wait_for_log() {
    local since="$1" pattern="$2" deadline=$((SECONDS + READY_TIMEOUT)) remaining line found=1
    exec {follow_fd}< <(docker logs --follow --since "$since" "$name" 2>&1)
    while remaining=$((deadline - SECONDS)); [ "$remaining" -gt 0 ] && IFS= read -r -t "$remaining" -u "$follow_fd" line; do
        if [[ "$line" == *"$pattern"* ]]; then found=0; break; fi
    done
    exec {follow_fd}<&-
    return "$found"
}

# tv-app keeps the fabric of its own commissioner in the KVS. It must still open its commissioning window
# when it restarts before anyone has commissioned it.
name=verify-tv-restart
docker rm -f "$name" >/dev/null 2>&1
started="$(date +%s.%N)"
if docker run -d -i --name "$name" --network host --entrypoint /root/apps/chip-tv-app "$IMAGE" \
    --discriminator 99 --passcode "$PASSCODE" --secured-device-port 5699 --secured-commissioner-port 5698 \
    --unsecured-commissioner-port 5697 --KVS /tmp/kvs-tv-restart >/dev/null; then
    if wait_for_log "$started" "Started commissioner"; then
        sleep 1
        restarted="$(date +%s.%N)"
        docker restart -t 5 "$name" >/dev/null
        if wait_for_log "$restarted" "discriminator=0099/00 cm=1"; then
            record "tv-app restart" ok "commissionable (cm=1) again after a restart with its commissioner fabric"
        else
            record "tv-app restart" FAIL "no cm=1 advertisement after the restart"
            docker logs --since "$restarted" "$name" 2>&1 | grep -E "Advertise commission|fabric" | tail -10
        fi
    else
        record "tv-app restart" FAIL "the commissioner did not start"
    fi
else
    record "tv-app restart" FAIL "docker run failed"
fi
docker rm -f "$name" >/dev/null 2>&1

tool_output="$(docker run --rm --network host --entrypoint sh "$IMAGE" -c '
    mkdir -p /run/dbus /tmp/chip-tool &&
    dbus-daemon --system --fork &&
    printf "[server]\nuse-ipv6=yes\n[publish]\ndisable-publishing=yes\n" > /etc/avahi/avahi-daemon.conf &&
    avahi-daemon --daemonize --no-drop-root --no-chroot &&
    timeout --foreground 60 /root/apps/chip-tool discover commissionables --storage-directory /tmp/chip-tool 2>&1
' 2>&1)"
if grep -q "Avahi client registered" <<<"$tool_output"; then
    record "chip-tool + dbus/avahi" ok "discover commissionables registered with Avahi"
else
    record "chip-tool + dbus/avahi" FAIL "no Avahi registration"
    tail -20 <<<"$tool_output"
fi

ota_dir="$(mktemp -d)"
container="$(docker create "$IMAGE")"
docker cp "$container:/root/apps/ota-requestor-app.ota" "$ota_dir/ota-requestor-app.ota"
docker rm "$container" >/dev/null
if header="$(python3 -I "$HERE/ota_header.py" "$ota_dir/ota-requestor-app.ota" 0xDEAD 0xBEEF 2 2.0 2>&1)"; then
    record "ota-requestor-app.ota header" ok "$header"
else
    record "ota-requestor-app.ota header" FAIL "$header"
fi

{
    echo "## Reeve CHIP apps image verification"
    echo
    echo "Image: \`$IMAGE\`"
    echo
    echo "| Check | Result | Detail |"
    echo "|---|---|---|"
    printf '%s\n' "${rows[@]}"
    echo
    if [ "$failures" -eq 0 ]; then echo "All checks passed."; else echo "**$failures check(s) failed.**"; fi
} >>"$SUMMARY"

[ "$failures" -eq 0 ]
