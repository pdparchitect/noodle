#!/usr/bin/env python3
"""Refresh pinned, offline provider contracts; never run by tests or during an app build.

Only operations under contract test and their referenced shapes are retained. Constraints,
wire names, authorization scopes and pagination parameters come from the provider models;
prose and unrelated operations are removed. Change a revision and digest together after
reviewing the upstream change. --source-dir can use previously downloaded originals.
"""

import argparse
import hashlib
import json
from pathlib import Path
import urllib.request

ROOT = Path(__file__).resolve().parents[1]
DESTINATION = ROOT / "Incubator/Pion/Tests/PionCoreTests/Fixtures/APIContracts"
SOURCES = {
    "ec2": ("boto/botocore", "24a10f741bf227e9750466c38f223879b695af9f",
            "botocore/data/ec2/2016-11-15/service-2.json",
            "f53a43d9a8130a570516b80e0204b32624e733c33e788004d813a7990ebb8d86"),
    "config": ("boto/botocore", "24a10f741bf227e9750466c38f223879b695af9f",
               "botocore/data/config/2014-11-12/service-2.json",
               "0c8ec75b9bc9447f2a88d46d36fcec0997336b9843e7750ae6c55890bb13f009"),
    "cloudasset": ("googleapis/google-api-go-client", "0fa1b28592c2d617a322953f46be7b4f719d6f8f",
                   "cloudasset/v1/cloudasset-api.json",
                   "68f965b7d67ade5dd7f47f2fb52e9771838d32f8a7bc71cac226336b751f0ee8"),
    "resourcegraph": ("Azure/azure-rest-api-specs", "e659427b1b79ccd4765fd072c0647bd87c1a8a65",
                      "specification/resourcegraph/resource-manager/Microsoft.ResourceGraph/ResourceGraph/stable/2022-10-01/resourcegraph.json",
                      "99c6932f31305c878b393a655afab3d1c1149af7ff276ce7c6dd136c0a1f7795"),
}
LICENSES = {
    "boto/botocore": ("LICENSE.txt", "Apache-2.0", "botocore", "0d542e0c8804e39aa7f37eb00da5a762149dc682d7829451287e11b938e94594"),
    "googleapis/google-api-go-client": ("LICENSE", "BSD-3-Clause", "google", "110244b02140866ee37d17fa7449436a377ec3b85a481fbb208f4c87964382de"),
    "Azure/azure-rest-api-specs": ("LICENSE", "MIT", "azure", "b37363bf2295aa0acde60ce78a60034a71a0955075fc01aa09cc23eadff44436"),
}


def compact(value):
    if isinstance(value, dict):
        return {key: compact(item) for key, item in value.items()
                if key not in {"documentation", "description", "externalDocs", "x-ms-examples"}}
    if isinstance(value, list):
        return [compact(item) for item in value]
    return value


def references(value, key):
    if isinstance(value, dict):
        if key in value:
            yield value[key]
        for item in value.values():
            yield from references(item, key)
    elif isinstance(value, list):
        for item in value:
            yield from references(item, key)


def closure(all_shapes, seeds, reference_key):
    kept = {}
    pending = list(seeds)
    while pending:
        name = pending.pop()
        if name in kept:
            continue
        kept[name] = all_shapes[name]
        pending.extend(references(kept[name], reference_key))
    return kept


def extract(name, source):
    if name in {"ec2", "config"}:
        names = ["DescribeInstances"] if name == "ec2" else ["ListDiscoveredResources", "BatchGetResourceConfig"]
        operations = {key: source["operations"][key] for key in names}
        # Error shapes are independent of successful response serialization and not covered here.
        operations = {key: {field: value for field, value in operation.items() if field != "errors"}
                      for key, operation in operations.items()}
        shapes = closure(source["shapes"], references(operations, "shape"), "shape")
        return {"dialect": "aws-sdk", "metadata": source["metadata"], "operations": operations, "shapes": shapes}
    if name == "cloudasset":
        method = source["resources"]["assets"]["methods"]["list"]
        schemas = closure(source["schemas"], references(method, "$ref"), "$ref")
        return {"dialect": "google-discovery", "rootUrl": source["rootUrl"], "method": method, "schemas": schemas}
    return {"dialect": "openapi-2", "info": source["info"], "host": source["host"],
            "paths": {"/providers/Microsoft.ResourceGraph/resources": source["paths"]["/providers/Microsoft.ResourceGraph/resources"]},
            "parameters": source["parameters"], "definitions": source["definitions"]}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source-dir", type=Path, help="Read pion-contract-NAME.json originals from this folder instead of downloading.")
    args = parser.parse_args()
    DESTINATION.mkdir(parents=True, exist_ok=True)
    for name, (repository, revision, path, digest) in SOURCES.items():
        url = f"https://raw.githubusercontent.com/{repository}/{revision}/{path}"
        if args.source_dir:
            original = (args.source_dir / f"pion-contract-{name}.json").read_bytes()
        else:
            with urllib.request.urlopen(url, timeout=60) as response:
                original = response.read()
        if hashlib.sha256(original).hexdigest() != digest:
            raise ValueError(f"{name}: upstream bytes do not match the pinned SHA-256")
        license_path, license_id, license_name, license_digest = LICENSES[repository]
        license_url = f"https://raw.githubusercontent.com/{repository}/{revision}/{license_path}"
        if args.source_dir:
            license_bytes = (args.source_dir / f"pion-license-{license_name}.txt").read_bytes()
        else:
            with urllib.request.urlopen(license_url, timeout=60) as response:
                license_bytes = response.read()
        if hashlib.sha256(license_bytes).hexdigest() != license_digest:
            raise ValueError(f"{name}: upstream license does not match its pinned SHA-256")
        (DESTINATION / f"LICENSE-{license_name}.txt").write_bytes(license_bytes)
        result = compact(extract(name, json.loads(original)))
        result["source"] = {"url": url, "revision": revision, "sha256": digest,
                            "license": license_id, "licenseUrl": license_url, "licenseSHA256": license_digest,
                            "notice": f"Derived from {repository}; see the bundled upstream license."}
        target = DESTINATION / f"{name}.json"
        target.write_text(json.dumps(result, indent=2, sort_keys=True) + "\n")
        print(f"{name}: {target.stat().st_size} bytes")


if __name__ == "__main__":
    main()
