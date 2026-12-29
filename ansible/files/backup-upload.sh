#!/bin/sh
# 가장 최근 백업을 파일 하나로 묶어 S3에 올린다. 객체 하나는 전부 올라가거나 아예 없으므로 반쪽 백업이 생기지 않는다.
set -eu
dir=/var/backups/sensor
name=$(ls $dir 2>/dev/null | grep 'Z$' | tail -1)
[ -n "$name" ] && [ "$name" != "$(cat /var/tmp/backup-uploaded 2>/dev/null)" ] || exit 0
tmp=$(mktemp); trap 'rm -f "$tmp"' EXIT
tar czf "$tmp" -C $dir "$name"
/snap/bin/aws s3 cp --only-show-errors "$tmp" "s3://$BUCKET/$name.tgz"
echo "$name" > /var/tmp/backup-uploaded
echo "업로드 완료: $name"
