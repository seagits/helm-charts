"""Render tests for the network access rules of the `application` chart (networkAccess values).

Run from the repository root:
    python3 -m unittest charts/application/ci/network_access_test.py -v

Set BASE_CHART_DIR to a copy of the previous chart (for example `git archive origin/master
charts/application | tar -x -C <dir>`) to also check that a default render is unchanged.
"""

import os
import subprocess
import tempfile
import unittest

import yaml

CHART = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
BASE_CHART = os.environ.get("BASE_CHART_DIR", "")

REL = "shop-abc123"
NS = "apps-env"


def render(values=None, chart=CHART, release=REL, namespace=NS):
    """Return the parsed manifests of `helm template` for the chart with the given values."""
    with tempfile.TemporaryDirectory() as tmp:
        cmd = ["helm", "template", release, chart, "--namespace", namespace]
        if values is not None:
            path = os.path.join(tmp, "values.yaml")
            with open(path, "w") as f:
                yaml.safe_dump(values, f)
            cmd += ["-f", path]
        out = subprocess.run(cmd, capture_output=True, text=True, check=True).stdout
    return [d for d in yaml.safe_load_all(out) if d]


def only(docs, kind):
    found = [d for d in docs if d.get("kind") == kind]
    return found


def netpol(values):
    found = only(render(values), "NetworkPolicy")
    if len(found) != 1:
        raise AssertionError(f"expected one NetworkPolicy, got {len(found)}")
    return found[0]


def enabled(**na):
    base = {"enabled": True}
    base.update(na)
    return {"networkAccess": base}


class DefaultRenderTests(unittest.TestCase):
    def test_no_values_renders_no_network_policy(self):
        self.assertEqual(only(render(), "NetworkPolicy"), [])

    def test_disabled_with_modes_set_renders_no_network_policy(self):
        # enabled is set by the worker only when a rule exists; a stray mode alone must not render one.
        values = {"networkAccess": {"enabled": False, "ingress": {"mode": "public"},
                                    "egress": {"mode": "restricted"}}}
        self.assertEqual(only(render(values), "NetworkPolicy"), [])

    def test_open_modes_render_no_network_policy(self):
        values = enabled(ingress={"mode": "open"}, egress={"mode": "open"})
        self.assertEqual(only(render(values), "NetworkPolicy"), [])

    @unittest.skipUnless(BASE_CHART, "set BASE_CHART_DIR to compare with the previous chart")
    def test_default_render_matches_previous_chart_except_chart_version(self):
        new = subprocess.run(["helm", "template", REL, CHART, "--namespace", NS], capture_output=True,
                             text=True, check=True).stdout
        old = subprocess.run(["helm", "template", REL, BASE_CHART, "--namespace", NS], capture_output=True,
                             text=True, check=True).stdout
        # Only the chart version label may differ: "application-0.10.0" vs "application-0.9.0".
        new_norm = new.replace("application-" + read_version(CHART), "application-" + read_version(BASE_CHART))
        self.assertEqual(new_norm, old)


def read_version(chart_dir):
    with open(os.path.join(chart_dir, "Chart.yaml")) as f:
        return str(yaml.safe_load(f)["version"])


class PolicyShapeTests(unittest.TestCase):
    def test_selects_this_release_pods_like_the_deployment(self):
        np = netpol(enabled(ingress={"mode": "public"}))
        dep = only(render(enabled(ingress={"mode": "public"})), "Deployment")[0]
        self.assertEqual(np["spec"]["podSelector"]["matchLabels"], dep["spec"]["selector"]["matchLabels"])

    def test_public_only_allows_the_ingress_namespaces_and_nothing_else(self):
        np = netpol(enabled(ingress={"mode": "public"}))
        self.assertEqual(np["spec"]["policyTypes"], ["Ingress"])
        froms = np["spec"]["ingress"][0]["from"]
        names = [f["namespaceSelector"]["matchLabels"]["kubernetes.io/metadata.name"] for f in froms]
        self.assertEqual(names, ["ingress-nginx", "traefik", "envoy-gateway-system"])
        for f in froms:
            self.assertNotIn("podSelector", f)

    def test_public_and_apps_adds_peers_by_stable_instance_label(self):
        np = netpol(enabled(ingress={"mode": "public_and_apps",
                                     "peers": [{"namespace": "apps-env", "instance": "inst-2"}]}))
        froms = np["spec"]["ingress"][0]["from"]
        peer = froms[-1]
        self.assertEqual(peer["namespaceSelector"]["matchLabels"]["kubernetes.io/metadata.name"], "apps-env")
        self.assertEqual(peer["podSelector"]["matchLabels"], {"seagit.io/instance": "inst-2"})

    def test_public_and_apps_with_no_peers_equals_public(self):
        a = netpol(enabled(ingress={"mode": "public_and_apps", "peers": []}))
        b = netpol(enabled(ingress={"mode": "public"}))
        self.assertEqual(a["spec"]["ingress"], b["spec"]["ingress"])

    def test_public_with_no_public_namespaces_denies_all_and_never_renders_null_from(self):
        # A rule with no `from` key allows every source. An empty list must render as `ingress: []`.
        np = netpol(enabled(ingress={"mode": "public"}, publicNamespaces=[]))
        self.assertEqual(np["spec"]["policyTypes"], ["Ingress"])
        self.assertEqual(np["spec"]["ingress"], [])

    def test_metrics_namespaces_are_allowed_when_ingress_is_restricted(self):
        np = netpol(enabled(ingress={"mode": "public"}, metricsNamespaces=["monitoring"]))
        names = [f["namespaceSelector"]["matchLabels"]["kubernetes.io/metadata.name"]
                 for f in np["spec"]["ingress"][0]["from"]]
        self.assertIn("monitoring", names)

    def test_egress_restricted_always_allows_dns_and_nothing_unless_picked(self):
        np = netpol(enabled(egress={"mode": "restricted", "peers": [], "cidrs": [], "internet": False}))
        self.assertEqual(np["spec"]["policyTypes"], ["Egress"])
        self.assertNotIn("ingress", np["spec"])
        self.assertEqual(len(np["spec"]["egress"]), 1)
        dns = np["spec"]["egress"][0]
        self.assertEqual(dns["to"][0]["namespaceSelector"]["matchLabels"]["kubernetes.io/metadata.name"],
                         "kube-system")
        ports = {(p["port"], p["protocol"]) for p in dns["ports"]}
        self.assertEqual(ports, {(53, "UDP"), (53, "TCP")})

    def test_egress_peer_by_instance_label_with_ports(self):
        np = netpol(enabled(egress={"mode": "restricted",
                                    "peers": [{"namespace": "apps-env", "instance": "db-9",
                                               "ports": [5432]}]}))
        rule = np["spec"]["egress"][1]
        self.assertEqual(rule["to"][0]["podSelector"]["matchLabels"], {"seagit.io/instance": "db-9"})
        self.assertEqual(rule["ports"], [{"port": 5432, "protocol": "TCP"}])

    def test_egress_peer_without_ports_has_no_ports_key(self):
        np = netpol(enabled(egress={"mode": "restricted",
                                    "peers": [{"namespace": "apps-env", "instance": "api-1", "ports": []}]}))
        self.assertNotIn("ports", np["spec"]["egress"][1])

    def test_cidr_rule_renders_ip_block_with_ports(self):
        np = netpol(enabled(egress={"mode": "restricted",
                                    "cidrs": [{"cidr": "203.0.113.0/24", "ports": [443]}]}))
        rule = np["spec"]["egress"][1]
        self.assertEqual(rule["to"], [{"ipBlock": {"cidr": "203.0.113.0/24"}}])
        self.assertEqual(rule["ports"], [{"port": 443, "protocol": "TCP"}])

    def test_internet_switch_excludes_private_and_metadata_ranges(self):
        np = netpol(enabled(egress={"mode": "restricted", "internet": True}))
        rule = np["spec"]["egress"][1]
        block = rule["to"][0]["ipBlock"]
        self.assertEqual(block["cidr"], "0.0.0.0/0")
        for cidr in ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "100.64.0.0/10", "169.254.0.0/16"]:
            self.assertIn(cidr, block["except"])

    def test_no_rule_has_an_empty_to_list(self):
        # An egress rule with no `to` allows every destination.
        np = netpol(enabled(egress={"mode": "restricted", "peers": [{"namespace": "a", "instance": "b"}],
                                    "cidrs": [{"cidr": "198.51.100.0/24"}], "internet": True}))
        for rule in np["spec"]["egress"]:
            self.assertTrue(rule.get("to"), rule)


class PodLabelTests(unittest.TestCase):
    def test_referenced_instance_pods_carry_the_stable_label(self):
        values = {"podLabels": {"seagit.io/instance": "inst-2"}}
        dep = only(render(values), "Deployment")[0]
        self.assertEqual(dep["spec"]["template"]["metadata"]["labels"]["seagit.io/instance"], "inst-2")

    def test_the_service_selects_on_the_label_of_a_named_app(self):
        values = {"podLabels": {"seagit.io/instance": "inst-2"}}
        svc = only(render(values), "Service")[0]
        self.assertEqual(svc["spec"]["selector"]["seagit.io/instance"], "inst-2")
        self.assertEqual(len(svc["spec"]["selector"]), 3)
        self.assertEqual(len(only(render(), "Service")[0]["spec"]["selector"]), 2)

    def test_default_pods_do_not_carry_the_label(self):
        dep = only(render(), "Deployment")[0]
        self.assertNotIn("seagit.io/instance", dep["spec"]["template"]["metadata"]["labels"])


if __name__ == "__main__":
    unittest.main()
