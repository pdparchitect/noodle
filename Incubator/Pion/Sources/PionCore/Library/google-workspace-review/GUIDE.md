# Google Workspace security review

Assess how the agreed Workspace tenant protects identities and information, and identify evidence-backed improvements.

## Setup and requirements

Confirm the customer and domains, organisational units, groups, user population and review period. Identify the Workspace edition, available security features, connected scopes and actual administrator visibility. Request owner-supplied settings or records where the tools cannot read them.

Agree data classifications and permitted external sharing. Treat business exceptions and unavailable features separately from unexplained configuration gaps.

## Investigation

- [ ] Establish directory and audit coverage, including suspended accounts, privileged users, delegated roles and retention limits.
- [ ] Record which account supplied each source and which organisational units and policies it could see. Request evidence for missing settings. A missing policy does not establish its value.
- [ ] Where Chrome is in scope, compare managed profiles, browser version counts and ChromeOS devices with the expected fleet. Check update gaps, policy sync and extensions with sensitive permissions. Trace exceptions to the reporting machines and review related Chrome security events and their outcomes.
- [ ] Review administrator protections, account recovery and available evidence of multi-factor enforcement and enrolment.
- [ ] Examine external and broad sharing, group membership and access to sensitive information within the agreed scope.
- [ ] Review application access, OAuth grants and domain-wide delegation where records are available; establish owner and purpose for privileged access.
- [ ] Inspect available mail authentication, forwarding and protection settings against the organisation's policy. Request evidence for settings not exposed by the connection.
- [ ] Review suspicious sign-ins, administrator changes and relevant sharing activity. Correlate events using timestamps and stable identifiers.
- [ ] Confirm exceptions and propose changes with owners, expected effects and a method to verify the result.

## Completion

Use report-template.md in a writable location and record supporting case evidence. Report edition, permissions and retention limitations. Distinguish a configured policy from evidence it applied to a specific population. Do not suspend users, revoke grants or change sharing merely because this guide is attached.

## Reference

[Google Workspace security checklists](https://knowledge.workspace.google.com/admin/security/security-checklists). Select the guidance appropriate to the organisation and confirm current feature availability.
