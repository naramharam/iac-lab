#!/bin/bash
# k3s 실행 파일을 지정한 버전으로 바꾼다. k3s를 멈춰도 파드는 계속 돈다.
#   k3s-switch.sh <서비스> <버전>           교체. 서버라면 바꾸기 전 DB를 이전 버전 이름으로 백업
#   k3s-switch.sh <서비스> <버전> restore   그 버전의 DB 백업까지 되돌림 (롤백)
set -euo pipefail
service=$1 version=$2 mode=${3:-}
new=/var/lib/k3s-bin/k3s-$version data=/var/lib/rancher/k3s/server backups=/var/lib/rancher/k3s-db-backup
[ -x "$new" ]
[ "$mode" != restore ] || [ ! -d $data ] || [ -d "$backups/$version" ] || { echo "$version DB 백업이 없어 롤백할 수 없음"; exit 1; }
if [ -f /etc/systemd/system/$service.service ]; then
  old=$(k3s --version | awk 'NR==1{print $3}')
  trap 'systemctl start $service' EXIT   # 중간에 실패해도 서비스는 다시 켠다
  systemctl stop $service
  if [ -d $data/db ]; then
    if [ "$mode" = restore ]; then
      rm -rf $data/db.failed; mv $data/db $data/db.failed; cp -a "$backups/$version" $data/db
    else
      mkdir -p -m 700 $backups; rm -rf "$backups/$old"; cp -a $data/db "$backups/$old"
    fi
  fi
fi
install -m 755 "$new" /usr/local/bin/k3s
