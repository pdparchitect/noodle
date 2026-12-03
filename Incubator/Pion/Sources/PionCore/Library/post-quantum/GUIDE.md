# Post-quantum readiness

Determine what is known about the estate's cryptographic dependencies and what must happen before a controlled transition.

## Setup and requirements

Agree the estate boundary: applications, endpoints, internal services, identity, PKI, signing, backups, devices and suppliers. Identify owners, data sensitivity, required confidentiality lifetime and any organisation-specific deadlines.

Request architecture and asset records, certificate inventories, protocol and library configuration, software versions and supplier roadmaps. Use approved read-only discovery. Record unknowns rather than extracting private keys, secrets or production plaintext.

## Investigation

- [ ] Build an inventory of cryptographic uses and their purpose: key establishment, authentication, signatures and stored-data protection. Include protocols, implementations, versions and owners.
- [ ] Separate configured capability, observed negotiation and unverified supplier statements. A certificate signature alone does not establish the negotiated key exchange.
- [ ] Identify dependencies on quantum-vulnerable public-key mechanisms and the data or signatures whose useful lifetime matters. Assess symmetric cryptography separately.
- [ ] Check documented support for standardised post-quantum mechanisms and approved hybrid approaches against the actual product version. Do not infer a capability from a product name.
- [ ] Identify interoperability, PKI, hardware, update, performance and supplier dependencies, including systems that cannot be upgraded.
- [ ] Rank transition work using data lifetime, impact, exposure, uncertainty and implementation lead time. Record the organisation's basis for each priority.
- [ ] Propose bounded testing, success criteria, ownership and rollback planning. Treat migration as separately authorised work.

## Completion

Populate report-template.md in a writable folder. Link inventory entries and findings to case evidence. State coverage, unobserved cryptography and unresolved supplier claims. A missing algorithm observation does not prove absence; do not declare the estate quantum-safe from an endpoint sample.

## References

[NIST migration discovery and inventory material](https://pages.nist.gov/nccoe-migration-post-quantum-cryptography/) and [NIST post-quantum standards announcement](https://csrc.nist.gov/News/2024/postquantum-cryptography-fips-approved/). Verify current algorithm and implementation guidance at assessment time.
