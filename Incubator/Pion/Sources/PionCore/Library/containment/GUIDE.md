# Containment procedure

Prepare a targeted response and verify its outcome. Attaching this procedure does not authorise an action.

## Setup and requirements

Read the case objective, evidence, lead's assessment and champion's instructions. Confirm the affected identities, devices, services and accounts by stable identifier. Establish the response owner, business impact, dependencies and available detection and containment connections.

Identify evidence that could be lost, service continuity needs and a recovery route. If the target, authority or expected impact is unclear, ask the champion before proceeding.

## Procedure

- [ ] Correlate the evidence supporting containment. Distinguish an observed compromise from an unconfirmed indicator.
- [ ] Preserve the relevant timeline and available evidence before an action that could destroy it. Record collection limitations and urgency.
- [ ] Propose the narrowest appropriate action. State exact targets, rationale, expected effect, side effects and dependencies.
- [ ] Establish how the prior state is recorded, how the change can be undone, and what cannot be restored automatically.
- [ ] Present the proposal to the champion. Use Pion's existing approval mechanism for any supported action; do not treat approval of one action as approval for additional targets or actions.
- [ ] After an approved action, read back state and examine relevant telemetry. Record success, partial completion, failure or uncertainty separately.
- [ ] On timeout or uncertain response, verify state before retrying. Escalate unexpected effects to the champion.
- [ ] Document remaining access paths and residual risk. Any reversal or further action follows its own authorisation requirements.

## Completion

Use report-template.md in a writable folder. Link the proposal, approval, operation result and independent verification to the case record. Recommend whether further containment, monitoring or recovery is needed. The champion decides when to close the investigation.

## Reference

[NIST incident-response recommendations](https://csrc.nist.gov/pubs/sp/800/61/r3/final). Apply the organisation's incident-response authority and requirements alongside this procedure.
