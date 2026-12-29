#!/bin/sh
# BEFORE(현재 클러스터 생성 시각)보다 오래된 백업 중 최신을 복원한다.
# 새 클러스터가 스스로 만든 거의 빈 백업을 고르지 않기 위해서다. DB 전체를 덮어쓴다.
set -eu
name=$(ls /backup | grep 'Z$' | awk -v b="$BEFORE" '$0 < b' | tail -1)
[ -n "$name" ] || { echo "이 클러스터보다 오래된 백업이 없음"; exit 1; }
influx restore --full "/backup/$name"
sh /app/reader.sh   # 전체 복원은 계정까지 백업 시점으로 되돌린다
echo "복원 완료: $name"
