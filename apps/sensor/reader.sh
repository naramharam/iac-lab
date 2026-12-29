#!/bin/sh
# 조회 API가 쓰는 읽기 전용 계정을 만든다. 이미 있으면 비밀번호만 맞춘다. 전체 복원 뒤에도 다시 실행한다.
set -eu
if influx v1 auth list --username api-reader --hide-headers 2>/dev/null | grep -q api-reader; then
  influx v1 auth set-password --username api-reader --password "$INFLUX_READ_PASSWORD" >/dev/null
else
  bucket=$(influx bucket list --org lab --name sensor --hide-headers | cut -f1)
  influx v1 auth create --org lab --username api-reader --password "$INFLUX_READ_PASSWORD" --read-bucket "$bucket" >/dev/null
fi
echo "읽기 전용 계정 준비됨"
