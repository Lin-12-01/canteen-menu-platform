"""Variant guard + password-policy tests (run in CI, no cloud access needed).

* the personal variant is applied (terraform.tfvars) and Kubernetes uses the same values
* every generated password follows the variant policy (min length 14, symbol required)
* manifests render and parse, probes/limits/zone spreading are present
"""

import re
import secrets
import string
from pathlib import Path

import pytest

from app.security import check_password

ROOT = Path(__file__).resolve().parents[1]
TFVARS = ROOT / "infra/envs/prod/terraform.tfvars"
PLATFORM_ENV = ROOT / "k8s/platform.env"
SECURITY_TF = ROOT / "infra/modules/security/main.tf"

VARIANT = {
    "theme": "Canteen menu",
    "resource_prefix": "ci-karim-assimov-5235",
    "vpc_cidr": "10.55.0.0/16",
    "traffic_pattern": "scheduled-peaks",
    "rpo_hours": 4,
    "rto_hours": 1,
    "monthly_budget_usd": 15,
    "db_engine": "mysql",
    "clickhouse_required": False,
    "cluster": "managed-k8s-if-credits",
    "hpa_cpu_target": 70,
    "password_min_length": 14,
    "password_require_symbol": True,
    "alert_cpu_pct": 60,
    "alert_5xx_per_min": 10,
    "backup_retention_days": 30,
}


def parse_tfvars(path: Path) -> dict:
    values = {}
    for line in path.read_text().splitlines():
        m = re.match(r'^\s*([a-z_0-9]+)\s*=\s*("[^"]*"|\[[^\]]*\]|[^\s#]+)', line)
        if not m:
            continue
        key, raw = m.groups()
        if raw.startswith('"'):
            values[key] = raw.strip('"')
        elif raw in ("true", "false"):
            values[key] = raw == "true"
        elif re.fullmatch(r"-?\d+", raw):
            values[key] = int(raw)
        else:
            values[key] = raw
    return values


def parse_env(path: Path) -> dict:
    out = {}
    for line in path.read_text().splitlines():
        m = re.match(r'^([A-Z_0-9]+)="?(.*?)"?$', line.strip())
        if m:
            out[m.group(1)] = m.group(2)
    return out


TF = parse_tfvars(TFVARS)
ENV = parse_env(PLATFORM_ENV)


@pytest.mark.parametrize("key", sorted(VARIANT))
def test_variant_value_in_tfvars(key):
    assert TF[key] == VARIANT[key], f"{key} in terraform.tfvars must equal the variant"


def test_kubernetes_uses_the_same_variant_values():
    prefix = TF["resource_prefix"]
    assert ENV["PREFIX"] == prefix
    assert ENV["PROJECT_ID"] == TF["project_id"]
    assert ENV["HPA_CPU_TARGET"] == str(TF["hpa_cpu_target"])
    assert ENV["PASSWORD_MIN_LENGTH"] == str(TF["password_min_length"])
    assert ENV["CLUSTER"] == f"{prefix}-gke"
    assert ENV["BUCKET"] == f"{prefix}-files"
    assert ENV["DB_NAME"] == TF["database_name"]
    # DB IPs are .10/.11 of the db subnet carved from the variant CIDR (10.55.8.0/24)
    base = ".".join(TF["vpc_cidr"].split(".")[:2])
    assert ENV["DB_PRIMARY_IP"] == f"{base}.8.10"
    assert ENV["DB_REPLICA_IP"] == f"{base}.8.11"
    assert "canteen" in ENV["APP_NAME"]


def test_no_secret_looking_values_in_variant_files():
    text = TFVARS.read_text() + PLATFORM_ENV.read_text()
    assert not re.search(r"(?i)(password|secret|token|private_key)\s*=\s*\"[^\"]{8,}\"", text)


# ---------------------------------------------------------------- passwords ---
SPECIALS = "!#%*-_=+"


def security_tf_policy() -> dict:
    """Read the random_password settings for DB users from the Terraform module."""
    tf = SECURITY_TF.read_text()
    block = re.search(r'resource "random_password" "db" \{(.*?)\n\}', tf, re.S).group(1)
    length_extra = int(re.search(r"length\s*=\s*var\.password_min_length\s*\+\s*(\d+)", block).group(1))
    special_set = re.search(r'override_special\s*=\s*"([^"]+)"', block).group(1)
    return {
        "length": TF["password_min_length"] + length_extra,
        "special": "var.password_require_symbol" in block,
        "special_set": special_set,
        "min_special": int(re.search(r"min_special\s*=\s*var\.password_require_symbol\s*\?\s*(\d+)", block).group(1)),
    }


def generate_like_terraform(policy: dict) -> str:
    """Same rules as random_password: length, min 2 of each class, specials from the set."""
    alphabet = string.ascii_letters + string.digits + (policy["special_set"] if policy["special"] else "")
    while True:
        p = "".join(secrets.choice(alphabet) for _ in range(policy["length"]))
        counts = (
            sum(c.isupper() for c in p),
            sum(c.islower() for c in p),
            sum(c.isdigit() for c in p),
            sum(c in policy["special_set"] for c in p),
        )
        if min(counts[:3]) >= 2 and counts[3] >= policy["min_special"]:
            return p


def test_terraform_password_settings_meet_variant():
    policy = security_tf_policy()
    assert policy["length"] >= VARIANT["password_min_length"]
    assert policy["special"] is VARIANT["password_require_symbol"]
    assert policy["min_special"] >= 1
    # characters that would break SQL literals, shell heredocs or the DB URL
    assert not set(policy["special_set"]) & set("'\"\\$`@/:")


def test_generated_passwords_pass_the_app_policy():
    policy = security_tf_policy()
    for _ in range(500):
        pw = generate_like_terraform(policy)
        result = check_password(pw, min_length=VARIANT["password_min_length"])
        assert result["ok"], (pw, result)


@pytest.mark.parametrize(
    "weak",
    ["canteen123", "Plov2026!", "password", "ALLUPPERCASE123!", "NoSymbolsButLong123"],
)
def test_weak_passwords_are_rejected_with_variant_length(weak):
    assert check_password(weak, min_length=VARIANT["password_min_length"])["ok"] is False


def test_startup_script_enforces_policy_in_mysql():
    script = (ROOT / "infra/modules/database/files/mysql-startup.sh").read_text()
    assert "component_validate_password" in script
    assert "validate_password.length = $PW_MIN" in script
    assert "validate_password.special_char_count = $SPECIAL" in script
    db_tf = (ROOT / "infra/modules/database/main.tf").read_text()
    assert re.search(r"mysql-pw-min-length\s*=\s*tostring\(var\.password_min_length\)", db_tf)


# ---------------------------------------------------------------- manifests ---
def render(text: str) -> str:
    env = dict(ENV, IMAGE="registry/canteen-menu:test", IMAGE_TAG="test", REPLICAS="2")
    return re.sub(r"\$\{([A-Z_]+)\}", lambda m: env.get(m.group(1), m.group(0)), text)


def load_docs():
    yaml = pytest.importorskip("yaml")
    docs = []
    for f in sorted((ROOT / "k8s").rglob("*.yaml")):
        docs += [d for d in yaml.safe_load_all(render(f.read_text())) if d]
    return docs


def test_manifests_render_and_follow_requirements():
    docs = load_docs()
    kinds = {d["kind"] for d in docs}
    for k in ("Deployment", "Service", "Ingress", "HorizontalPodAutoscaler", "PodDisruptionBudget", "CronJob"):
        assert k in kinds
    deploy = next(d for d in docs if d["kind"] == "Deployment")
    assert int(deploy["spec"]["replicas"]) >= 2
    spec = deploy["spec"]["template"]["spec"]
    c = spec["containers"][0]
    assert c["livenessProbe"]["httpGet"]["path"] == "/healthz"
    assert c["readinessProbe"]["httpGet"]["path"] == "/readyz"
    assert c["resources"]["requests"] and c["resources"]["limits"]
    assert spec["securityContext"]["runAsNonRoot"] is True
    assert any(t["topologyKey"] == "topology.kubernetes.io/zone" for t in spec["topologySpreadConstraints"])
    hpa = next(d for d in docs if d["kind"] == "HorizontalPodAutoscaler")
    assert hpa["spec"]["minReplicas"] >= 2
    assert hpa["spec"]["metrics"][0]["resource"]["target"]["averageUtilization"] == VARIANT["hpa_cpu_target"]
    cm = next(d for d in docs if d["kind"] == "ConfigMap")
    assert "${DB_PASSWORD}" in cm["data"]["DB_URL"]  # filled by the app, never rendered
    assert cm["data"]["DB_URL"].startswith("mysql+pymysql://app_rw:")
    assert cm["data"]["PASSWORD_MIN_LENGTH"] == str(VARIANT["password_min_length"])
    crons = [d for d in docs if d["kind"] == "CronJob"]
    assert len(crons) == 4 and all(d["spec"]["timeZone"] == "Asia/Almaty" for d in crons)
    assert not any(d["kind"] == "Secret" for d in docs), "secrets must not live in git"
