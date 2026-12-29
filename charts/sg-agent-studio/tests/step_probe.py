# Isolation probe for step pods: runs step_probe.sh as a Job under a chosen ServiceAccount, prints the checks.
# usage: python3 step_probe.py <job-name> <namespace> <serviceAccount> <labels-json>   (env: KUBECTL, KUBE_CONTEXT)
import json, subprocess, sys, os
name, ns, sa, labels = sys.argv[1], sys.argv[2], sys.argv[3], json.loads(sys.argv[4])
here = os.path.dirname(os.path.abspath(__file__))
script = open(os.path.join(here, "step_probe.sh")).read()
KC = [os.environ.get("KUBECTL", "kubectl"), "--context", os.environ.get("KUBE_CONTEXT", "kind-agentstudio-platform")]
job = {
  "apiVersion": "batch/v1", "kind": "Job",
  "metadata": {"name": name, "namespace": ns, "labels": labels},
  "spec": {"backoffLimit": 0, "template": {
    "metadata": {"labels": labels},
    "spec": {
      "serviceAccountName": sa, "restartPolicy": "Never", "automountServiceAccountToken": False,
      "securityContext": {"runAsNonRoot": True, "runAsUser": 10001, "seccompProfile": {"type": "RuntimeDefault"}},
      "containers": [{
        "name": "probe", "image": "busybox:1.37", "imagePullPolicy": "Never",
        "command": ["sh", "-c", script],
        "securityContext": {"allowPrivilegeEscalation": False, "capabilities": {"drop": ["ALL"]}},
      }],
    }}}}
subprocess.run(KC + ["apply", "-f", "-"], input=json.dumps(job).encode(), check=True, stdout=subprocess.DEVNULL)
subprocess.run(KC + ["-n", ns, "wait", "--for=condition=complete", f"job/{name}", "--timeout=120s"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
print(f"== {name} ({ns}, sa={sa})")
subprocess.run(KC + ["-n", ns, "logs", f"job/{name}"])
