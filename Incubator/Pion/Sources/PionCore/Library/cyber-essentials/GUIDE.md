# Cyber Essentials readiness

Establish whether everything in scope meets the Cyber Essentials requirements, and what must change before the self-assessment is submitted or a Cyber Essentials Plus audit begins. This is readiness work; the Certification Body decides whether the organisation is certified.

## Setup and requirements

Agree with the champion whether the target is Cyber Essentials (the verified self-assessment) or Cyber Essentials Plus (the self-assessment followed by an assessor's technical audit), and the date it will be submitted. The current requirements are NCSC's *Requirements for IT Infrastructure* v3.3 (April 2026), answered through IASME's Danzell question set. An assessment started under an earlier question set has six months to finish under it. Ask which Certification Body the organisation uses, and for any previous certificate, its scope and the assessor's comments.

Cyber Essentials passes or fails on every requirement for everything in scope: there is no partial credit. Since November 2025, not using MFA on a cloud service that offers it fails the assessment outright.

QUESTIONNAIRE.md lists the scope questions and every requirement of the five technical controls, with what to check, the evidence, who to ask and which Pion tools can check it, followed by the common reasons assessments fail. Use it as the coverage checklist.

## Investigation

- [ ] Agree the scope boundary: the business unit, network boundary and locations, and the reason for any sub-set left out. Check it against what the identity, endpoint and cloud tools show, since end-user devices and cloud services can never be left out.
- [ ] Build the inventory the self-assessment asks for: every in-scope device type with its operating system and version, network devices, and every cloud service holding organisational data.
- [ ] Work through QUESTIONNAIRE.md for scope and all five controls. Keep a request list of what owners must supply, and chase it.
- [ ] For every cloud service, record who provides each control under the shared responsibility model, and where the provider commits to it.
- [ ] Find every account with MFA missing where the service offers it, every administrator who also uses that account for email or browsing, and every in-scope software version that is unsupported or more than 14 days behind a high or critical fix.
- [ ] For Plus, check the samples the assessor will test: the external IP addresses, and a representative set of each device type and build, including how they receive email and browse.
- [ ] Recommend remediation, an owner and a recheck for each gap, and what must be true before submission.

## Completion

Copy report-template.md into a writable location. Record evidence and findings through the case tool. Start each evidence result with the requirement it supports, the date it is true as of, and the location and SHA-256 of any collected file. Mark each requirement met, not met or not assessed, and give the reason for anything out of scope. Never describe this review as certification.

## Reference

The requirements are Crown copyright and IASME's question set is its own, so this item links to them instead of copying them.

- [Cyber Essentials: Requirements for IT Infrastructure v3.3](https://www.ncsc.gov.uk/files/cyber-essentials-requirements-for-it-infrastructure-v3-3.pdf), NCSC, April 2026: the requirements QUESTIONNAIRE.md follows.
- [IASME: preview the self-assessment questions](https://iasme.co.uk/cyber-essentials/preview-the-self-assessment-questions-for-cyber-essentials/): the Danzell question set the organisation will answer.
- [Cyber Essentials Plus: Illustrative Test Specification v3.2](https://www.ncsc.gov.uk/files/cyber-essentials-plus-test-specification-v3-2.pdf), NCSC: what a Plus assessor tests. Check for a newer version before relying on it.
