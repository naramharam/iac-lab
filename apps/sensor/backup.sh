#!/bin/sh
# 5분마다 전체 백업. 끝난 것만 이름을 바꿔, 만들다 만 백업이 복원에 쓰이지 않게 한다.
set -eu
name=$(date -u +%Y%m%dT%H%M%SZ)
rm -rf /backup/*.tmp
influx backup "/backup/$name.tmp"
mv "/backup/$name.tmp" "/backup/$name"
ls /backup | grep 'Z$' | head -n -288 | while read -r old; do rm -rf "/backup/$old"; done   # 24시간치 보관
influx write --org lab --bucket sensor "backup success=1i"   # 알림이 마지막 성공 시각을 본다
echo "백업 완료: $name"
