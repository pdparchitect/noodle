# SOC 2 readiness

Establish which controls have supporting evidence and which gaps need an owner. This is readiness work; the organisation's auditor determines the examination and opinion.

## Setup and requirements

Confirm the service and system boundary, selected Trust Services categories, control owners and intended examination with the champion. Agree whether it is a Type 1 (design as of one date) or a Type 2 (design and operation over a review period, commonly 3–12 months), and the date or period. Request the organisation's control matrix, system description, policies, prior findings and evidence location. Use the criteria and editions agreed with the auditor. Do not treat draft criteria as adopted requirements.

Identify the connected services and folders available to this team. Ask for missing access or owner-supplied records; inaccessible evidence is an assessment limitation, not proof of a failed control.

QUESTIONNAIRE.md lists every criterion with the questions to ask, the typical evidence, who to ask and which Pion tools can collect it, followed by the common pitfalls to check first. Use it as the coverage checklist, mapped to the organisation's own control matrix when there is one.

## Investigation

- [ ] Document the system boundary, service commitments, external dependencies and exclusions.
- [ ] Map each in-scope control to its owner, expected evidence and review method using the supplied control matrix.
- [ ] Work through QUESTIONNAIRE.md for the common criteria and each selected category. Keep a request list of what owners must supply, and chase it.
- [ ] List subservice organisations, collect their SOC reports and bridge letters, and record the controls they expect the organisation to run.
- [ ] For each sample, record the population, how its completeness was shown, the selection method, dates, source and limitations. Agree sample sizes with the auditor. Distinguish the documented control design from evidence that it operated during the period.
- [ ] Link each gap to collected evidence and the applicable supplied criterion or control. Ask owners about contradictory or incomplete records.
- [ ] Recommend remediation, an owner and a proposed review date for each gap; identify what must be checked again.

## Completion

Copy report-template.md into a writable location. Record evidence and findings through the case tool. Start each evidence result with the criteria it supports, the period or date it covers, and the location and SHA-256 of any collected file, so it can be found and checked again. Separate supported, partial, missing and not-assessed evidence coverage; only mark an exclusion or non-applicability with a documented rationale. Present open questions and the evidence still needed. Never label this review an auditor's opinion or certification.

## Reference

These are copyrighted or licensed, so this item links to them instead of copying them. Consult the organisation's agreed criteria and the auditor's instructions for the actual assessment.

- [AICPA 2017 Trust Services Criteria with revised points of focus (2022)](https://www.aicpa-cima.com/resources/download/2017-trust-services-criteria-with-revised-points-of-focus-2022): the criteria QUESTIONNAIRE.md is keyed to. Free with an AICPA account.
- [AICPA SOC 2 description criteria](https://www.aicpa-cima.com/resources/download/get-description-criteria-for-your-organizations-soc-2-r-report): what the system description must contain.
- [AICPA mapping of the Trust Services Criteria to ISO 27001](https://www.aicpa-cima.com/resources/download/mapping-2017-trust-services-criteria-to-iso-27001), for members; check which ISO edition it uses. Also the [mapping to CSA's Cloud Controls Matrix](https://www.aicpa-cima.com/resources/download/mapping-2017-trust-services-criteria-to-csas-cloud-controls-matrix).
- [CSA Cloud Controls Matrix and CAIQ v4.1](https://cloudsecurityalliance.org/artifacts/cloud-controls-matrix-v4-1): the security questionnaire customers commonly send. Its answers are useful evidence, and it maps to SOC 2.
