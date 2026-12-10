#!/bin/bash
# Linux hardening evidence from a DB VM and a GKE node.
source "$(dirname "$0")/../lib.sh"
kube_ctx; OUT="$EVIDENCE/hardening.txt"
{
  for r in primary replica; do
    log "== $r: services, users, open ports, patching"
    on_db "$r" 'systemctl status mysql --no-pager | head -5; ps -o user,pid,cmd -C mysqld; sudo ss -tulpn; systemctl list-timers mysql-backup.timer --no-pager; cat /etc/apt/apt.conf.d/20auto-upgrades; sudo ls -l /etc/mysql/canteen/; sudo sshd -T | grep -Ei "passwordauthentication|permitrootlogin"; uname -r'
  done
  log "== GKE nodes: OS image, no external IPs"
  kubectl get nodes -o wide
  NODE=$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')
  log "== $NODE: systemctl status kubelet/containerd + open ports (kubectl debug, host namespace)"
  DBG=$(kubectl debug "node/$NODE" --profile=sysadmin --image=busybox:1.36 -- sh -c \
    'chroot /host systemctl status kubelet containerd --no-pager | grep -E "●|Active:"; echo "--- listening sockets (host network)"; netstat -tulpn' \
    2>&1 | grep -o 'node-debugger-[a-z0-9-]*' | head -1)
  kubectl wait --for=jsonpath='{.status.phase}'=Succeeded "pod/$DBG" --timeout=120s >/dev/null || true
  kubectl logs "$DBG"; kubectl delete pod "$DBG" --wait=false
  log "== app containers run as uid 10001, read-only root fs"
  POD=$(kubectl -n "$NAMESPACE" get pods -l app=canteen-menu -o jsonpath='{.items[0].metadata.name}')
  kubectl -n "$NAMESPACE" exec "$POD" -- sh -c 'id; touch /should-fail 2>&1 || true; ls -l /var/run/secrets/canteen/'
} 2>&1 | tee "$OUT"
