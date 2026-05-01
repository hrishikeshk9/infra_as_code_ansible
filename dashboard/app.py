"""
K3s IaC Dashboard — Flask REST API
Endpoints:
  GET  /api/status     — cluster health & component status
  POST /api/run        — execute a deployment script
  GET  /api/logs/<log> — retrieve execution log
"""

import os
import subprocess
import re
from pathlib import Path
from flask import Flask, jsonify, request, send_from_directory

app = Flask(__name__, static_folder="static")

PROJECT_ROOT = Path(__file__).resolve().parent.parent.parent
LOGS_DIR = PROJECT_ROOT / "logs"
LOGS_DIR.mkdir(exist_ok=True)

KUBECONFIG = os.environ.get("KUBECONFIG", "/etc/rancher/k3s/k3s.yaml")

# Allowlisted scripts (basename only, must be .sh)
ALLOWED_SCRIPTS = {"install.sh", "teardown.sh"}


def _run_kubectl(args: list[str]) -> dict:
    """Run a kubectl command and return parsed output."""
    try:
        result = subprocess.run(
            ["kubectl"] + args,
            capture_output=True, text=True, timeout=30,
            env={**os.environ, "KUBECONFIG": KUBECONFIG},
        )
        return {"ok": result.returncode == 0, "output": result.stdout.strip()}
    except (subprocess.TimeoutExpired, FileNotFoundError) as exc:
        return {"ok": False, "output": str(exc)}


@app.route("/")
def index():
    return send_from_directory(app.static_folder, "index.html")


@app.route("/api/status")
def cluster_status():
    nodes = _run_kubectl(["get", "nodes", "-o", "wide", "--no-headers"])
    pods = _run_kubectl(["get", "pods", "--all-namespaces", "--no-headers"])
    components = {}
    for ns in ["metallb-system", "ingress-nginx", "cert-manager", "minio",
                "monitoring", "arc-systems", "arc-runners", "backup"]:
        result = _run_kubectl(["get", "pods", "-n", ns, "--no-headers"])
        components[ns] = {
            "healthy": result["ok"] and len(result["output"]) > 0,
            "pods": result["output"],
        }
    return jsonify({
        "cluster_reachable": nodes["ok"],
        "nodes": nodes["output"],
        "pod_summary": pods["output"][:2000],
        "components": components,
    })


@app.route("/api/run", methods=["POST"])
def run_script():
    data = request.get_json(force=True)
    script = data.get("script", "")
    env = data.get("environment", "")

    # Validate script name — prevent path traversal
    script_basename = os.path.basename(script)
    if script_basename not in ALLOWED_SCRIPTS:
        return jsonify({"error": "Script not allowed"}), 400

    # Validate environment name — alphanumeric + hyphens only
    if not re.match(r"^[a-z0-9-]+$", env):
        return jsonify({"error": "Invalid environment name"}), 400

    script_path = PROJECT_ROOT / "deployments" / script_basename
    if not script_path.is_file():
        return jsonify({"error": "Script not found"}), 404

    logfile = LOGS_DIR / f"{script_basename}-{env}.log"

    with open(logfile, "w") as log:
        proc = subprocess.Popen(
            ["bash", str(script_path), env],
            stdout=log, stderr=subprocess.STDOUT,
            cwd=str(PROJECT_ROOT),
        )

    return jsonify({
        "message": f"Started {script_basename} for {env}",
        "pid": proc.pid,
        "logfile": logfile.name,
    })


@app.route("/api/logs/<logfile>")
def get_log(logfile):
    # Sanitize filename
    safe_name = os.path.basename(logfile)
    log_path = LOGS_DIR / safe_name
    if not log_path.is_file():
        return jsonify({"error": "Log not found"}), 404
    return log_path.read_text(), 200, {"Content-Type": "text/plain"}


if __name__ == "__main__":
    app.run(host="0.0.0.0", port=8080, debug=False)
