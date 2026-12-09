#!/usr/bin/env bash
set -euo pipefail

usage() {
  echo "usage: $0 <runtime-image> <test-image> chart|deploy|ct" >&2
  exit 2
}

[ "$#" -eq 3 ] || usage

runtime_image=$1
test_image=$2
mode=$3
case "$mode" in
  chart | deploy | ct) ;;
  *) usage ;;
esac

test_dir=$(cd "$(dirname "$0")" && pwd)
repo_dir=$(dirname "$test_dir")
venv_python=/opt/pykmip/bin/python
cluster=pykmip-test
namespace=pykmip-test
name=pykmip
port=5696
host=$name.$namespace.svc
pod_selector=app.kubernetes.io/name=$name
tls_secret=pykmip-tls
client_secret=pykmip-test-certs
grace_seconds=15
# The kubelet sends SIGKILL at the end of the grace period, so a deletion this slow was not a clean stop.
delete_limit_seconds=20
# renovate: datasource=github-releases depName=cert-manager/cert-manager
cert_manager_version=v1.21.3
cluster_issuer=pykmip-test-ca
cert_manager_manifest=https://github.com/cert-manager/cert-manager/releases/download/$cert_manager_version/cert-manager.yaml
failures=0
created_cluster=false
installed_cert_manager=false
created_issuer=false
# The probes must stay out of the server log for this long.
quiet_seconds=60

fail() {
  echo "FAIL $*" >&2
  failures=$((failures + 1))
}

pass() {
  echo "ok   $*"
}

# Helm and kustomize take the repository and the tag as two values.
image_repository=${runtime_image%:*}
image_tag=${runtime_image##*:}
if [ "$image_repository" = "$runtime_image" ] || [ -z "$image_tag" ] || [[ "$image_tag" == */* ]]; then
  echo "FAIL runtime image $runtime_image must have the form <repository>:<tag>" >&2
  exit 1
fi

for image in "$runtime_image" "$test_image"; do
  if ! docker image inspect "$image" >/dev/null 2>&1; then
    echo "FAIL image $image not found" >&2
    exit 1
  fi
done

# The directory is inside the repo, because a docker VM on macOS mounts only paths under the home directory.
mkdir -p "$test_dir/out"
run_dir=$(mktemp -d "$test_dir/out/kind.XXXXXX")
# A kubeconfig of its own keeps the current context of the caller unchanged.
export KUBECONFIG=$run_dir/kubeconfig

cleanup() {
  local status=$?
  if [ "$status" -ne 0 ] || [ "$failures" -ne 0 ]; then
    echo "pods and last server log lines" >&2
    kubectl get pods --all-namespaces -o wide >&2 2>&1 || true
    kubectl -n "$namespace" describe pods >&2 2>&1 || true
    kubectl -n "$namespace" logs -l "$pod_selector" --tail 40 >&2 2>&1 || true
  fi
  if [ "$created_cluster" = true ]; then
    kind delete cluster --name "$cluster" >/dev/null 2>&1 || true
  else
    kubectl delete namespace "$namespace" --ignore-not-found >/dev/null 2>&1 || true
    # A cluster that stays must not keep the test CA key.
    if [ "$created_issuer" = true ]; then
      kubectl delete clusterissuer "$cluster_issuer" --ignore-not-found >/dev/null 2>&1 || true
      kubectl -n cert-manager delete secret "$cluster_issuer" --ignore-not-found >/dev/null 2>&1 || true
    fi
    if [ "$installed_cert_manager" = true ]; then
      kubectl delete -f "$cert_manager_manifest" --ignore-not-found >/dev/null 2>&1 || true
    fi
  fi
  rm -rf "$run_dir"
}
trap cleanup EXIT

if grep -q -x "$cluster" <<<"$(kind get clusters 2>/dev/null)"; then
  kind get kubeconfig --name "$cluster" >"$KUBECONFIG"
else
  created_cluster=true
  kind create cluster --name "$cluster" --config "$test_dir/kind-config.yaml" --wait 120s
fi
kind load docker-image "$runtime_image" "$test_image" --name "$cluster"

bash "$test_dir/gen-certs.sh" "$run_dir/certs" "$host" "$name"

if [ "$mode" = ct ]; then
  if ! kubectl get namespace cert-manager >/dev/null 2>&1; then
    installed_cert_manager=true
  fi
  kubectl apply --server-side -f "$cert_manager_manifest" >/dev/null
  kubectl -n cert-manager wait --for=condition=Available deployment --all --timeout=180s
  created_issuer=true
  # A ClusterIssuer reads its CA Secret from the namespace of cert-manager.
  kubectl -n cert-manager create secret tls "$cluster_issuer" \
    --cert "$run_dir/certs/ca.crt" --key "$run_dir/certs/ca.key" \
    --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  cat >"$run_dir/cluster-issuer.yaml" <<YAML
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata:
  name: $cluster_issuer
spec:
  ca:
    secretName: $cluster_issuer
YAML
  # The webhook can refuse requests for a few seconds after its Deployment is Available.
  issuer_applied=false
  for _ in $(seq 1 30); do
    if kubectl apply -f "$run_dir/cluster-issuer.yaml" >/dev/null 2>&1; then
      issuer_applied=true
      break
    fi
    sleep 2
  done
  if [ "$issuer_applied" != true ]; then
    kubectl apply -f "$run_dir/cluster-issuer.yaml"
  fi
  kubectl wait --for=condition=Ready "clusterissuer/$cluster_issuer" --timeout=60s
  pass "cert-manager $cert_manager_version and the ClusterIssuer $cluster_issuer are ready"
fi

kubectl delete namespace "$namespace" --ignore-not-found >/dev/null
kubectl create namespace "$namespace" >/dev/null
if [ "$mode" != ct ]; then
  kubectl -n "$namespace" create secret generic "$tls_secret" \
    --from-file "tls.crt=$run_dir/certs/tls.crt" \
    --from-file "tls.key=$run_dir/certs/tls.key" \
    --from-file "ca.crt=$run_dir/certs/ca.crt" >/dev/null
fi
# The ClusterIssuer signs with the same CA, so these client certs work in every mode.
kubectl -n "$namespace" create secret generic "$client_secret" \
  --from-file "ca.crt=$run_dir/certs/ca.crt" \
  --from-file "client.crt=$run_dir/certs/client.crt" \
  --from-file "client.key=$run_dir/certs/client.key" \
  --from-file "foreign-client.crt=$run_dir/certs/foreign-client.crt" \
  --from-file "foreign-client.key=$run_dir/certs/foreign-client.key" \
  --from-file "noeku-client.crt=$run_dir/certs/noeku-client.crt" \
  --from-file "noeku-client.key=$run_dir/certs/noeku-client.key" >/dev/null

if [ "$mode" = chart ]; then
  helm install "$name" "$repo_dir/charts/pykmip" --namespace "$namespace" \
    --wait --timeout 180s \
    --set "image.repository=$image_repository" \
    --set "image.tag=$image_tag" \
    --set "tls.existingSecret=$tls_secret" >/dev/null
elif [ "$mode" = deploy ]; then
  mkdir "$run_dir/overlay"
  # kustomize takes a base only as a relative path.
  cat >"$run_dir/overlay/kustomization.yaml" <<YAML
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
namespace: $namespace
resources:
  - ../../../../deploy
images:
  - name: ghcr.io/imusmanmalik/pykmip
    newName: $image_repository
    newTag: $image_tag
YAML
  kubectl apply -k "$run_dir/overlay" >/dev/null
  kubectl -n "$namespace" rollout status "deployment/$name" --timeout=180s >/dev/null
else
  # The image is only in the kind node, so the chart must not use its published default.
  # The release stays after ct for the client Job, and the cleanup deletes its namespace.
  (cd "$repo_dir" && ct install --config ct.yaml --all --namespace "$namespace" --skip-clean-up \
    --helm-extra-set-args "--set=image.repository=$image_repository --set=image.tag=$image_tag")
  # ct picks a random release name, so the client finds the Service by its label.
  host=$(kubectl -n "$namespace" get service -l "$pod_selector" -o jsonpath='{.items[0].metadata.name}').$namespace.svc
fi
pass "$mode install is ready"

server_log() {
  kubectl -n "$namespace" logs -l "$pod_selector" --tail=-1 2>&1
}

server_log_count() {
  server_log | grep -c -F -- "$1" || true
}

# run_job <name> [client-arg]...
# Prints the client output. The exit status is 0 only when the Job completes.
run_job() {
  local job=$1 conditions
  shift
  {
    cat <<YAML
apiVersion: batch/v1
kind: Job
metadata:
  name: $job
  namespace: $namespace
spec:
  backoffLimit: 0
  template:
    spec:
      restartPolicy: Never
      automountServiceAccountToken: false
      securityContext:
        runAsNonRoot: true
        runAsUser: 65532
        runAsGroup: 65532
        fsGroup: 65532
        seccompProfile:
          type: RuntimeDefault
      volumes:
        - name: certs
          secret:
            secretName: $client_secret
            defaultMode: 0440
      containers:
        - name: client
          image: $test_image
          imagePullPolicy: IfNotPresent
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            capabilities:
              drop:
                - ALL
          volumeMounts:
            - name: certs
              mountPath: /certs
              readOnly: true
          args:
            - "--host"
            - "$host"
            - "--port"
            - "$port"
            - "--ca"
            - "/certs/ca.crt"
YAML
    printf '            - "%s"\n' "$@"
  } | kubectl apply -f - >/dev/null
  for _ in $(seq 1 120); do
    conditions=$(kubectl -n "$namespace" get job "$job" \
      -o jsonpath='{.status.conditions[?(@.status=="True")].type}')
    case "$conditions" in
      *Complete*)
        kubectl -n "$namespace" logs "job/$job" 2>&1
        return 0
        ;;
      *Failed*)
        kubectl -n "$namespace" logs "job/$job" 2>&1 || true
        return 1
        ;;
    esac
    sleep 1
  done
  echo "job $job did not finish in 120 seconds"
  return 1
}

good_job() {
  local job=$1
  shift
  run_job "$job" --cert /certs/client.crt --key /certs/client.key "$@"
}

# expect_refused <job> <name> <refusal> <client-reason> <server-log-text> [client-arg]...
# The client must get the reason from the server, and the server must log its own reason for this attempt.
expect_refused() {
  local job=$1 name=$2 refusal=$3 want_reason=$4 log_text=$5
  shift 5
  local lines_before lines_after client_output got_reason
  lines_before=$(server_log_count "$log_text")
  if ! client_output=$(run_job "$job" "$@" --expect-refused "$refusal"); then
    echo "$client_output" >&2
    fail "$name is not refused by the server"
    return
  fi
  got_reason=$(sed -n 's/^refused ok reason=//p' <<<"$client_output")
  if [ "$got_reason" != "$want_reason" ]; then
    fail "$name, want client reason $want_reason, got '$got_reason'"
    return
  fi
  # The session thread can log after the client has its answer.
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    lines_after=$(server_log_count "$log_text")
    if [ "$lines_after" -gt "$lines_before" ]; then
      pass "$name is refused, client got $got_reason, server logged '${log_text# - }'"
      return
    fi
    sleep 0.5
  done
  fail "$name, client got $got_reason, but the server did not log '$log_text'"
}

if client_output=$(good_job round-trip); then
  pass "round trip with the client cert"
else
  echo "$client_output" >&2
  fail "round trip with the client cert"
fi

# ct covers the chart install with the ci values. The refusal, restart and log checks run in chart mode.
if [ "$mode" = ct ]; then
  if [ "$failures" -ne 0 ]; then
    echo "$failures check(s) failed" >&2
    exit 1
  fi
  echo "all checks passed"
  exit 0
fi

expect_refused refused-foreign-ca "client cert from a foreign CA" tls-alert TLSV1_ALERT_UNKNOWN_CA \
  ' - ERROR - [SSL: CERTIFICATE_VERIFY_FAILED]' \
  --cert /certs/foreign-client.crt --key /certs/foreign-client.key

expect_refused refused-no-eku "client cert without the clientAuth EKU" kmip-auth AUTHENTICATION_NOT_SUCCESSFUL \
  ' - ERROR - The extended key usage extension is missing from the client certificate.' \
  --cert /certs/noeku-client.crt --key /certs/noeku-client.key

expect_refused refused-no-cert "client without a cert" tls-alert SSLV3_ALERT_HANDSHAKE_FAILURE \
  ' - ERROR - [SSL: PEER_DID_NOT_RETURN_A_CERTIFICATE]'

kept_uid=""
if client_output=$(good_job keep-key --keep); then
  kept_uid=$(sed -n 's/^uid=//p' <<<"$client_output" | tail -n 1)
fi
if [ -n "$kept_uid" ]; then
  pass "created the key $kept_uid and kept it"
else
  echo "$client_output" >&2
  fail "create a key and keep it"
fi

# The log goes away with the pod, so the checks on it run before the pod deletion.
server_log >"$run_dir/server.log"
for operation in Create Get Activate Encrypt Decrypt Revoke Destroy; do
  if grep -q -- " - kmip.server.engine - INFO - Processing operation: $operation\$" "$run_dir/server.log"; then
    pass "server log has the $operation operation"
  else
    fail "server log does not have the $operation operation"
  fi
done

data_owner=$(kubectl -n "$namespace" exec "deployment/$name" -- "$venv_python" -c '
import os
directory = os.stat("/var/lib/pykmip")
database = os.stat("/var/lib/pykmip/pykmip.db")
print("%d:%d %o %d:%d" % (directory.st_uid, directory.st_gid, directory.st_mode & 0o7777, database.st_uid, database.st_gid))')
echo "info data volume owner, mode and database owner are $data_owner"
if [ "${data_owner##* }" = "65532:65532" ]; then
  pass "the server user owns the database on the claim"
else
  fail "the database on the claim has owner ${data_owner##* }, want 65532:65532"
fi

old_pod=$(kubectl -n "$namespace" get pods -l "$pod_selector" -o jsonpath='{.items[0].metadata.name}')
# The pod object goes away with its status, so a watch records the exit code of the container.
kubectl -n "$namespace" get pod "$old_pod" --watch \
  -o jsonpath='{.status.containerStatuses[0].state.terminated.exitCode}{"\n"}' >"$run_dir/old-pod-exit-codes" 2>/dev/null &
watch_pid=$!
delete_start=$SECONDS
kubectl -n "$namespace" delete pod "$old_pod" --timeout=60s >/dev/null
delete_seconds=$((SECONDS - delete_start))
kill "$watch_pid" 2>/dev/null || true
wait "$watch_pid" 2>/dev/null || true

# The Deployment status can still show the old pod as available, so the wait is for a pod with a new name.
new_pod=""
for _ in $(seq 1 60); do
  new_pod=$(kubectl -n "$namespace" get pods -l "$pod_selector" \
    -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' | grep -v -x -F -- "$old_pod" | head -n 1 || true)
  if [ -n "$new_pod" ]; then
    break
  fi
  sleep 1
done
if [ -z "$new_pod" ]; then
  echo "FAIL no new pod after the deletion of $old_pod" >&2
  exit 1
fi
kubectl -n "$namespace" wait --for=condition=Ready "pod/$new_pod" --timeout=120s >/dev/null
ready_at=$SECONDS
ready_seconds=$((ready_at - delete_start))

exit_code=$(grep -v '^$' "$run_dir/old-pod-exit-codes" | tail -n 1 || true)
echo "info pod deletion took $delete_seconds seconds with a grace period of $grace_seconds seconds, container exit code ${exit_code:-not seen}, new pod ready after $ready_seconds seconds"
# 0 is a clean exit and 143 is an exit on SIGTERM. A missing exit code proves nothing, so it fails too.
if [ "$exit_code" != 0 ] && [ "$exit_code" != 143 ]; then
  fail "the old pod has the container exit code ${exit_code:-not seen}, want 0 or 143"
elif [ "$delete_seconds" -gt "$delete_limit_seconds" ]; then
  fail "pod deletion took $delete_seconds seconds, want at most $delete_limit_seconds"
else
  pass "the old pod stopped before the grace period ended"
fi

if [ -n "$kept_uid" ]; then
  if client_output=$(good_job get-kept-key --get-uid "$kept_uid"); then
    pass "the key $kept_uid is still there after the pod restart"
  else
    echo "$client_output" >&2
    fail "get the key $kept_uid after the pod restart"
  fi
fi

# The new pod got no refused client, so every handshake failure or traceback in its log is from a probe.
quiet_left=$((quiet_seconds - (SECONDS - ready_at)))
if [ "$quiet_left" -gt 0 ]; then
  sleep "$quiet_left"
fi
kubectl -n "$namespace" logs "$new_pod" >"$run_dir/new-pod.log" 2>&1
probe_lines=$(grep -c -E -- 'Failure running TLS handshake| - ERROR - |^Traceback ' "$run_dir/new-pod.log" || true)
if ! grep -q -- ' - kmip.server - INFO - Server successfully bound socket handler' "$run_dir/new-pod.log"; then
  fail "the log of the new pod does not have the bound socket line"
elif [ "$probe_lines" -eq 0 ]; then
  pass "the probes logged no handshake error in $((SECONDS - ready_at)) seconds of Ready"
else
  fail "the server log has $probe_lines handshake error or traceback lines after $((SECONDS - ready_at)) seconds of Ready"
fi

if [ "$failures" -ne 0 ]; then
  echo "$failures check(s) failed" >&2
  exit 1
fi
echo "all checks passed"
