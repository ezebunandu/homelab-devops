#!/usr/bin/env bash
# post-apply.sh
#
# Human-run post-apply helper for the production Talos cluster. Do not run until
# the production Terraform apply/bootstrap has been explicitly approved and has
# completed successfully.
set -euo pipefail

BOOTSTRAP_NODE_IP="${BOOTSTRAP_NODE_IP:-192.168.227.20}"
KUBECONFIG_OUT="${KUBECONFIG_OUT:-./kubeconfig}"
TALOSCONFIG_OUT="${TALOSCONFIG_OUT:-./talosconfig}"

umask 077
terraform output -raw kubeconfig > "${KUBECONFIG_OUT}"
terraform output -raw talosconfig > "${TALOSCONFIG_OUT}"

export KUBECONFIG="${KUBECONFIG_OUT}"

# Use the first control plane directly for initial bootstrap checks. The Talos
# VIP should become the long-term API endpoint once LAN ARP behavior is verified.
kubectl config set-cluster prod --server="https://${BOOTSTRAP_NODE_IP}:6443"

echo "Wrote kubeconfig to ${KUBECONFIG_OUT}"
echo "Wrote talosconfig to ${TALOSCONFIG_OUT}"
echo "Store both securely outside git; they are ignored by this directory's .gitignore."

echo "Waiting briefly for nodes to become reachable before installing Cilium..."
kubectl wait --for=condition=Ready node --all --timeout=120s 2>/dev/null || true

helm repo add cilium https://helm.cilium.io/ 2>/dev/null || true
helm repo update

helm upgrade --install cilium cilium/cilium \
  --namespace kube-system \
  --set kubeProxyReplacement=true \
  --set k8sServiceHost="${BOOTSTRAP_NODE_IP}" \
  --set k8sServicePort=6443 \
  --set securityContext.capabilities.ciliumAgent="{CHOWN,KILL,NET_ADMIN,NET_RAW,IPC_LOCK,SYS_ADMIN,SYS_RESOURCE,DAC_OVERRIDE,FOWNER,SETGID,SETUID}" \
  --set securityContext.capabilities.cleanCiliumState="{NET_ADMIN,SYS_ADMIN,SYS_RESOURCE}" \
  --set cgroup.autoMount.enabled=false \
  --set cgroup.hostRoot=/sys/fs/cgroup

kubectl -n kube-system rollout status daemonset/cilium --timeout=5m
kubectl wait --for=condition=Ready node --all --timeout=10m
kubectl get nodes -o wide
