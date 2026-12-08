# ISO 27001 readiness

Review the organisation's information security management system (ISMS) and the evidence supporting its declared scope. This guide organises readiness work; it does not replace the licensed standard or a certification assessment.

## Setup and requirements

Agree the organisational boundary, sites, systems and review period with the champion. The current edition is ISO/IEC 27001:2022 with Amendment 1:2024, which adds climate change to clauses 4.1 and 4.2. Ask whether the organisation is preparing for stage 1, stage 2 or a surveillance audit. Request access to the organisation's licensed requirements, ISMS scope, risk methodology and register, risk treatment plan, Statement of Applicability, policies, internal audits and management reviews.

Identify document owners and available connected services. Record missing access, unavailable records and exclusions explicitly. Use the organisation's actual requirements and risk decisions when evaluating applicability.

QUESTIONNAIRE.md lists clauses 4–10 and every Annex A control with the questions to ask, the typical evidence, who to ask, which Pion tools can collect it and which documented information is mandatory, followed by sampling, freshness and the common pitfalls to check first. Use it as the coverage checklist.

## Investigation

- [ ] Check every "Doc" row in QUESTIONNAIRE.md: the documented information exists, is approved and is current. Keep a request list of what owners must supply, and chase it.
- [ ] Confirm the stated scope, interested parties, responsibilities and security objectives.
- [ ] Trace selected risks from assessment through treatment, ownership, approval and review.
- [ ] Examine the Statement of Applicability and the reasoning for inclusions and exclusions against the supplied requirements.
- [ ] For the Annex A controls the SoA includes, work through QUESTIONNAIRE.md and compare documented arrangements with evidence of operation. Record how samples were selected and which time period they cover.
- [ ] Review the evidence of competence, monitoring, internal audit, management review and corrective-action follow-through within scope.
- [ ] Investigate contradictions with the responsible owners. Distinguish missing evidence, an observed gap and a justified exclusion.

## Completion

Use report-template.md in a writable folder. Link findings to the case evidence and to the exact clause or control references. Start each evidence result with the clauses or controls it supports, the period or date it covers, and the location and SHA-256 of any collected file, so it can be found and checked again. Propose owners and next checks. Show unassessed areas and blockers; do not infer organisation-wide conformity from a technical configuration sample.

## Reference

These are copyrighted or licensed, so this item links to them instead of copying them. Obtain the organisation's licensed text for detailed requirements.

- [ISO/IEC 27001:2022](https://www.iso.org/standard/27001) and [Amendment 1:2024](https://www.iso.org/standard/88435.html): the requirements QUESTIONNAIRE.md is keyed to. ISO/IEC 27002:2022 gives guidance for each Annex A control.
- [NIST CSF 2.0 informative references](https://www.nist.gov/cyberframework/csf-20-informative-references), including a mapping from ISO/IEC 27001:2022, for organisations that also report against the NIST Cybersecurity Framework.
- [AICPA mapping of the Trust Services Criteria to ISO 27001](https://www.aicpa-cima.com/resources/download/mapping-2017-trust-services-criteria-to-iso-27001), for members, when SOC 2 evidence is reused; check which ISO edition it uses.
- [CSA Cloud Controls Matrix and CAIQ v4.1](https://cloudsecurityalliance.org/artifacts/cloud-controls-matrix-v4-1): the security questionnaire customers commonly send, with mappings to ISO 27001.
