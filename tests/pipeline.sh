#!/usr/bin/env bash
# 배포할 설정 파일 그대로 센서 -> MQTT -> Telegraf -> InfluxDB를 띄워, 센서 2개의 값이 DB까지 가는지 검사한다.
# 직접 만든 조회 API도 빌드해 같은 값을 돌려주는지, DB가 죽으면 503을 주는지 본다.
# 문법은 맞지만 데이터가 흐르지 않는 실수(docs/postmortem-2026-12-29.md)를 배포 전에 잡는다.
set -euo pipefail
app="$(cd "$(dirname "$0")/../apps/sensor" && pwd)"
net=pipeline-test-$$
image() { grep -hoE "image: $1:[^ ]+" "$app"/*.yaml | head -1 | cut -d' ' -f2; }   # 배포와 같은 버전
run() { docker run -d --network "$net" --name "$net-$1" --network-alias "$1" "${@:2}" >/dev/null; }
cleanup() { docker rm -f "$net"-{api,publisher,telegraf,mosquitto,influxdb} >/dev/null 2>&1 || true; docker network rm "$net" >/dev/null 2>&1 || true; }
trap cleanup EXIT
docker build -q -t iac-lab-api:test "$app/../../api" >/dev/null
docker run --rm -v "$app/../../api/test_app.py:/test_app.py:ro" iac-lab-api:test python -B /test_app.py
docker run --rm -v "$app/../..:/repo:ro" --entrypoint promtool "$(image prom/prometheus)" test rules /repo/tests/slo-test.yaml
docker network create "$net" >/dev/null

run mosquitto -v "$app/mosquitto.conf:/mosquitto/config/mosquitto.conf:ro" "$(image eclipse-mosquitto)"
run influxdb -e DOCKER_INFLUXDB_INIT_MODE=setup -e DOCKER_INFLUXDB_INIT_USERNAME=lab -e DOCKER_INFLUXDB_INIT_PASSWORD=ci-only-password \
  -e DOCKER_INFLUXDB_INIT_ORG=lab -e DOCKER_INFLUXDB_INIT_BUCKET=sensor -e DOCKER_INFLUXDB_INIT_ADMIN_TOKEN=ci-only-token \
  -e INFLUX_TOKEN=ci-only-token -e INFLUX_READ_PASSWORD=ci-only-read -v "$app/reader.sh:/app/reader.sh:ro" "$(image influxdb)"
run publisher -v "$app/publish.sh:/app/publish.sh:ro" "$(image eclipse-mosquitto)" sh /app/publish.sh
run telegraf -e INFLUX_TOKEN=ci-only-token -v "$app/telegraf.conf:/etc/telegraf/telegraf.conf:ro" "$(image telegraf)"
run api -e INFLUX_READ_PASSWORD=ci-only-read --read-only --cap-drop ALL iac-lab-api:test
api() { docker exec "$net-api" python -c 'import sys,urllib.request as u,urllib.error as e
try: r=u.urlopen("http://localhost:8000/sensors",timeout=10)
except e.HTTPError as x: r=x
print(r.status, r.read().decode())'; }

query='from(bucket:"sensor") |> range(start:-5m) |> filter(fn:(r)=>r._measurement=="env" and r._field=="temp") |> last()'
SECONDS=0
while [ $SECONDS -lt 60 ]; do
  out=$(docker exec "$net-influxdb" influx query --org lab --token ci-only-token "$query" 2>/dev/null || true)
  if grep -q sensor/house1 <<<"$out" && grep -q sensor/house2 <<<"$out"; then echo "통과: 센서 2개의 값이 DB에 저장됨 (${SECONDS}초)"; ok=1; break; fi
  sleep 2
done
if [ -z "${ok:-}" ]; then
  echo "실패: 60초 안에 센서 값이 DB에 도착하지 않음"
  docker logs --tail 15 "$net-telegraf" 2>&1
  exit 1
fi
fail() { echo "실패: $1: $out"; docker logs --tail 15 "$net-api" 2>&1; exit 1; }
for _ in 1 2; do docker exec "$net-influxdb" sh /app/reader.sh; done   # 두 번 실행해도 안전해야 한다
out=$(api); [[ $out == 200* && $out == *sensor/house1*temp* && $out == *sensor/house2*temp* ]] || fail "API가 센서 값을 주지 않음"
out=$(docker exec "$net-influxdb" curl -s -o /dev/null -w "%{http_code}" -u api-reader:ci-only-read --data-binary "env temp=1" "http://localhost:8086/write?db=sensor")
[[ $out == 403 ]] || fail "읽기 전용 계정이 쓰기에 성공함"
docker stop "$net-influxdb" >/dev/null; sleep 1.5   # API의 1초 캐시가 끝나기를 기다린다
out=$(api); [[ $out == 503* ]] || fail "DB가 죽었는데 503이 아님"
t=$SECONDS; docker stop "$net-api" >/dev/null; [ $((SECONDS - t)) -lt 5 ] || fail "API가 종료 신호를 무시함"
echo "통과: API가 센서 2개의 값을 주고, DB가 죽으면 503"
