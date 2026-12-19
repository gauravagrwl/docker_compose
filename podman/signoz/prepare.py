"""Create a local-only Podman-ready Compose file from Foundry's generated file."""
from pathlib import Path
import sys
import yaml

base = Path(__file__).resolve().parent / "pours" / "deployment"
source = base / "compose.yaml"
target = base / "compose.local.yaml"

if not source.is_file():
    sys.exit("Run foundryctl forge -f casting.yaml in signoz/ first.")

compose = yaml.safe_load(source.read_text())
services = compose["services"]
if "ingester" not in services:
    sys.exit("Foundry service layout changed: inspect compose.yaml before deploying.")

# The default Foundry Compose publishes UI and OTLP ports on all interfaces.
# Retain the port numbers, but bind host ports to loopback only.
for service in services.values():
    ports = service.get("ports", [])
    for i, port in enumerate(ports):
        if isinstance(port, dict):
            port["host_ip"] = "127.0.0.1"
        else:
            parts = str(port).rsplit(":", 2)
            if len(parts) == 1:
                # Avoid dynamically publishing a port to every interface.
                ports[i] = f"127.0.0.1:{parts[0]}:{parts[0]}"
            else:
                ports[i] = f"127.0.0.1:{parts[-2]}:{parts[-1]}"

# Add a private network shared only by SigNoz's ingestion service and our Vector.
ingester = services["ingester"]
networks = ingester.get("networks") or {"default": {}}
if isinstance(networks, list):
    networks = {name: {} for name in networks}
networks["trading_ingest"] = {"aliases": ["signoz-ingester"]}
ingester["networks"] = networks
compose.setdefault("networks", {})["trading_ingest"] = {
    "external": True,
    "name": "trading_signoz_ingest",
}
if "default" in networks:
    compose["networks"].setdefault("default", {})

target.write_text(yaml.safe_dump(compose, sort_keys=False))
print(f"Created {target}")
