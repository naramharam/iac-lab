#!/usr/bin/env bash
# 배포할 설정 파일 그대로 센서 -> MQTT -> Telegraf -> InfluxDB를 띄워, 센서 2개의 값이 DB까지 가는지 검사한다.
# 문법은 맞지만 데이터가 흐르지 않는 실수(docs/postmortem-2026-12-29.md)를 배포 전에 잡는다.
set -euo pipefail
app="$(cd "$(dirname "$0")/../apps/sensor" && pwd)"
net=pipeline-test-$$
image() { grep -hoE "image: $1:[^ ]+" "$app"/*.yaml | head -1 | cut -d' ' -f2; }   # 배포와 같은 버전
run() { docker run -d --network "$net" --name "$net-$1" --network-alias "$1" "${@:2}" >/dev/null; }
cleanup() { docker rm -f "$net"-{publisher,telegraf,mosquitto,influxdb} >/dev/null 2>&1 || true; docker network rm "$net" >/dev/null 2>&1 || true; }
trap cleanup EXIT
docker network create "$net" >/dev/null

run mosquitto -v "$app/mosquitto.conf:/mosquitto/config/mosquitto.conf:ro" "$(image eclipse-mosquitto)"
run influxdb -e DOCKER_INFLUXDB_INIT_MODE=setup -e DOCKER_INFLUXDB_INIT_USERNAME=lab -e DOCKER_INFLUXDB_INIT_PASSWORD=ci-only-password \
  -e DOCKER_INFLUXDB_INIT_ORG=lab -e DOCKER_INFLUXDB_INIT_BUCKET=sensor -e DOCKER_INFLUXDB_INIT_ADMIN_TOKEN=ci-only-token "$(image influxdb)"
run publisher -v "$app/publish.sh:/app/publish.sh:ro" "$(image eclipse-mosquitto)" sh /app/publish.sh
run telegraf -e INFLUX_TOKEN=ci-only-token -v "$app/telegraf.conf:/etc/telegraf/telegraf.conf:ro" "$(image telegraf)"

query='from(bucket:"sensor") |> range(start:-5m) |> filter(fn:(r)=>r._measurement=="env" and r._field=="temp") |> last()'
SECONDS=0
while [ $SECONDS -lt 60 ]; do
  out=$(docker exec "$net-influxdb" influx query --org lab --token ci-only-token "$query" 2>/dev/null || true)
  if grep -q sensor/house1 <<<"$out" && grep -q sensor/house2 <<<"$out"; then echo "통과: 센서 2개의 값이 DB에 저장됨 (${SECONDS}초)"; exit 0; fi
  sleep 2
done
echo "실패: 60초 안에 센서 값이 DB에 도착하지 않음"
docker logs --tail 15 "$net-telegraf" 2>&1
exit 1
