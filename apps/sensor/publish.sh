#!/bin/sh
# 가짜 센서 2개의 온습도를 10초마다 발행
while true; do
  for h in 1 2; do
    m=$(awk -v h=$h -v s="$(date +%s)" 'BEGIN{srand(s+h); printf "{\"temp\":%.2f,\"humid\":%.2f}", 22+h+2*sin(s/300)+rand(), 60+5*cos(s/300)+rand()}')
    mosquitto_pub -h mosquitto -t "sensor/house$h" -m "$m" || echo "publish failed" >&2
  done
  sleep 10
done
