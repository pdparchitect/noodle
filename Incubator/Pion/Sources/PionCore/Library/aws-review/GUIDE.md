# AWS security review

Assess the agreed AWS estate using evidence from the connected tools and owner-supplied records.

## Setup and requirements

Agree the organisation, account identifiers, regions, workloads, exclusions and observation period. Identify the accounts and roles actually covered by each connection. Use read-only access for the assessment and record denied or unavailable capabilities.

Confirm business-critical services and data classifications with their owners. Prefer inventory, configuration and existing telemetry; active probes need their own explicit scope and authorisation.

## Investigation

- [ ] Establish inventory coverage. Record account and region coverage, pagination or retention limits, inaccessible services and unrecorded resources.
- [ ] Review human and workload identities, privileged roles, trust relationships, MFA evidence, access-key use and externally accessible permissions.
- [ ] Inspect public exposure through network rules, endpoints and resource policies; distinguish an exposed configuration from a verified reachable path.
- [ ] Assess available audit and detection coverage, retention, delivery and relevant gaps. Compare configuration with actual recent records.
- [ ] Review data protection and key ownership, encryption settings, backups and evidence of recovery checks for selected critical workloads.
- [ ] Relate findings to business impact and affected resources. Ask owners to confirm intentional exceptions and compensating controls.
- [ ] Produce a prioritised list of recommended changes with exact targets and verification steps.

## Completion

Copy report-template.md to a writable folder. Record queries, collection times, resource identifiers and scope limitations with the evidence. Mark each review area assessed, partially assessed or unavailable. Never infer that a missing result means the resource or risk does not exist. Changes remain subject to Pion's normal approval requirements.

## Reference

[AWS Well-Architected security guidance](https://docs.aws.amazon.com/wellarchitected/latest/security-pillar/welcome.html). Check the current service documentation and the organisation's policies before recommending a configuration change.
