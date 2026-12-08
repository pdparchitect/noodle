# ISO 27001 evidence questionnaire

One row per requirement of ISO/IEC 27001:2022, including Amendment 1:2024, and per Annex A control, so nothing in scope is skipped. The questions and evidence lists are Pion's own wording, keyed to the clause and control numbers and short titles. They are not the standard's text: read the organisation's licensed copy for the exact requirements, and ISO/IEC 27002:2022 for guidance on each control.

How to use it:

- Clauses 4–10 are mandatory for every ISMS. No exclusions are allowed there.
- An Annex A control can be excluded only in the Statement of Applicability (SoA), with a reason. Check every control against the SoA, and only ask for evidence of operation for the controls it includes.
- "Doc" marks documented information the standard explicitly requires. Missing documented information is usually a nonconformity at certification.
- "Who to ask" names the usual role to request the evidence from; confirm the actual person with the champion, since small organisations combine roles. "Pion tools" names what can collect or check it; "—" means only a person can supply it. Record supplied documents as evidence too, naming who supplied them and when.

## Clauses 4–10

| Ref | Topic | Ask | Typical evidence | Who to ask | Pion tools |
| --- | --- | --- | --- | --- | --- |
| 4.1 | Context of the organisation | Which internal and external issues affect the ISMS, and was climate change considered, as Amendment 1:2024 requires? | Context analysis, including the climate change decision | top management, ISMS manager | — |
| 4.2 | Interested parties | Who are the interested parties, which of their requirements does the ISMS address, including any climate-related ones? | Interested-party register with requirements | top management, ISMS manager | — |
| 4.3 | Scope (Doc) | Is the scope written down with boundaries, interfaces and dependencies, and does it match reality? | Scope statement; compare with the identity and cloud inventory | ISMS manager | cloud and identity tools to check it |
| 4.4 | ISMS | Are the ISMS processes and how they interact defined? | ISMS manual or process map | ISMS manager | — |
| 5.1 | Leadership | How does top management show commitment: resources, direction, review? | Management review minutes, budget approvals, signed policy | top management | — |
| 5.2 | Policy (Doc) | Is there an approved information security policy with objectives and commitments, communicated to staff? | Policy with approval date, communication record | top management | — |
| 5.3 | Roles | Are security roles assigned, and is someone responsible for ISMS conformance and reporting? | Role assignments, RACI, appointment letters | top management | — |
| 6.1.1 | Risks and opportunities | How were risks and opportunities to the ISMS itself identified and planned for? | Planning record, ISMS-level risk list | ISMS manager | — |
| 6.1.2 | Risk assessment process (Doc) | Are risk criteria and acceptance criteria defined, and does the method give consistent, comparable results? | Risk methodology | ISMS manager | — |
| 6.1.3 | Risk treatment process and SoA (Doc) | Was treatment chosen for each risk, compared with Annex A, and recorded in an SoA with justifications and implementation status? Did risk owners approve the plan and the residual risk? | Risk treatment plan, SoA, risk owner approvals | ISMS manager, risk owners | — |
| 6.2 | Objectives (Doc) | Are security objectives measurable, owned, resourced and tracked? | Objectives with measures, owners, deadlines and results | ISMS manager | — |
| 6.3 | Planning of changes | Are changes to the ISMS planned and controlled? | Change records for the ISMS | ISMS manager | — |
| 7.1 | Resources | Are adequate people and budget provided? | Budget, staffing plan | top management | — |
| 7.2 | Competence (Doc) | Are the competences needed for security roles defined, and is there evidence people have them? | Role requirements, CVs, certificates, training records | HR | — |
| 7.3 | Awareness | Do staff know the policy, their part in it and what happens if they don't follow it? | Awareness training completion, phishing simulations | HR, security lead | Proofpoint |
| 7.4 | Communication | Is it decided what to communicate about security, to whom, when and by whom? | Communication plan, records | ISMS manager | — |
| 7.5 | Documented information | Are ISMS documents identified, reviewed, approved, versioned and access controlled? | Document register, version history, approval records | ISMS manager | Google Workspace or Entra for document access |
| 8.1 | Operational planning and control (Doc) | Are the processes needed to meet requirements controlled, including outsourced ones? | Operating procedures, supplier controls | ISMS manager | — |
| 8.2 | Risk assessment performed (Doc) | Are risk assessments run at planned intervals and after significant changes? | Dated risk assessment results | ISMS manager | — |
| 8.3 | Risk treatment performed (Doc) | Is the treatment plan carried out, with results recorded? | Treatment status, closed actions | risk owners | — |
| 9.1 | Monitoring and measurement (Doc) | What is measured, how, when, by whom, and with what results? | Metrics, KPI reports, dashboards | ISMS manager | SIEM, endpoint and identity tools for data |
| 9.2 | Internal audit (Doc) | Is there an audit programme covering the whole ISMS, with independent auditors and reported results? | Audit programme, audit reports, auditor independence | internal auditor | — |
| 9.3 | Management review (Doc) | Has management reviewed the ISMS with all the required inputs, and recorded decisions? | Review minutes with inputs and decisions | top management | — |
| 10.1 | Continual improvement | How is the ISMS improved over time? | Improvement log, trend of metrics | ISMS manager | — |
| 10.2 | Nonconformity and corrective action (Doc) | Are nonconformities recorded with their cause, correction, corrective action and a check that the action worked? | Nonconformity and corrective action log | ISMS manager | — |

## Annex A 5: Organisational controls

| Ref | Topic | Ask | Typical evidence | Who to ask | Pion tools |
| --- | --- | --- | --- | --- | --- |
| A.5.1 | Policies for information security | Are topic policies approved, published, acknowledged and reviewed? | Policy set, review dates, acknowledgements | ISMS manager | — |
| A.5.2 | Roles and responsibilities | Are security responsibilities assigned and known? | Role descriptions | ISMS manager | — |
| A.5.3 | Segregation of duties | Are conflicting duties separated, especially for administration and approvals? | Role matrix, admin role holders | IT admin | identity and cloud tools; GitHub for self-approval |
| A.5.4 | Management responsibilities | Do managers require staff to follow policy? | Manager briefings, enforcement records | ISMS manager | — |
| A.5.5 | Contact with authorities | Who contacts regulators, law enforcement and others, and when? | Contact list, procedure | ISMS manager | — |
| A.5.6 | Special interest groups | Is the organisation in security forums or groups? | Memberships | ISMS manager | — |
| A.5.7 | Threat intelligence | Is threat information collected, analysed and acted on? | Threat feeds, reports, actions taken | security operations | OTX, GreyNoise, VirusTotal, CVE feeds |
| A.5.8 | Security in project management | Do projects include security requirements and risk assessment? | Project templates, security sign-offs | project or product lead | — |
| A.5.9 | Inventory of assets | Is there a current inventory of information and associated assets, each with an owner? | Asset inventory, compared with what the tools find | IT admin | cloud tools, endpoint tools, identity tools |
| A.5.10 | Acceptable use | Are acceptable-use rules written down and acknowledged? | Acceptable use policy, acknowledgements | ISMS manager | — |
| A.5.11 | Return of assets | Are assets returned when people leave? | Leaver checklists, device return records | IT admin, HR | endpoint tools |
| A.5.12 | Classification | Is information classified by sensitivity? | Classification scheme | ISMS manager | — |
| A.5.13 | Labelling | Is information labelled according to its class? | Labelling settings, sample documents | IT admin | Google Workspace, Entra |
| A.5.14 | Information transfer | Are rules and agreements in place for transferring information? | Transfer policy, sharing settings, TLS | IT admin | Google Workspace, Entra, Cloudflare |
| A.5.15 | Access control | Is there an access control policy based on business need? | Policy, role model | ISMS manager | — |
| A.5.16 | Identity management | Is the full life cycle of identities managed, including service accounts? | Joiner, mover and leaver records, account population | IT admin | identity tools, against HR's joiner and leaver lists |
| A.5.17 | Authentication information | Are passwords and secrets issued and handled securely? | Password policy, MFA settings, secrets manager use | IT admin | identity tools, cloud tools |
| A.5.18 | Access rights | Are access rights granted on approval, reviewed regularly and removed on leaving? | Access reviews, leaver deprovisioning times | IT admin | identity and cloud tools |
| A.5.19 | Supplier relationships | Are supplier risks identified and managed? | Supplier register with risk ratings | vendor owner | identity tools for third-party app grants |
| A.5.20 | Security in supplier agreements | Do contracts include security requirements? | Contract clauses, DPAs | vendor owner, legal | — |
| A.5.21 | ICT supply chain | Are risks from ICT products and services and their components managed? | Software inventory, dependency policy | engineering lead | GitHub; SecurityContext for packages |
| A.5.22 | Supplier monitoring and change | Is supplier performance reviewed and changes managed? | Supplier reviews, SOC reports, certificates | vendor owner | — |
| A.5.23 | Cloud services | Are buying, using, managing and leaving cloud services governed? | Cloud policy, provider assurance reports, exit plans | platform lead | cloud tools |
| A.5.24 | Incident management planning | Is there an incident management process with roles? | Incident response plan | security lead | — |
| A.5.25 | Assessing security events | Are events assessed and classified as incidents or not? | Triage records | security operations | SIEM and endpoint tools; Pion Investigations |
| A.5.26 | Responding to incidents | Are incidents responded to by the documented process? | Incident records | security lead | Pion Investigations |
| A.5.27 | Learning from incidents | Are lessons learned and fed back into controls? | Post-incident reviews, follow-up actions | security lead | Pion Investigations |
| A.5.28 | Collection of evidence | Is incident evidence collected and kept in a way that preserves it? | Evidence handling procedure, chain of custody | security lead | Pion case records and Audit Log |
| A.5.29 | Security during disruption | Is security maintained during a disruption? | BCP security provisions | platform lead | — |
| A.5.30 | ICT readiness for business continuity | Is ICT continuity planned and tested against recovery objectives? | DR plan, test results, recovery objectives | platform lead | cloud backup settings |
| A.5.31 | Legal and contractual requirements | Are legal, regulatory and contractual requirements identified and kept current? | Register of legal requirements | legal | — |
| A.5.32 | Intellectual property | Are intellectual property rights and licences respected? | Licence inventory | legal | — |
| A.5.33 | Protection of records | Are records protected from loss, falsification and unauthorised access? | Retention schedule, log immutability settings | legal, platform lead | cloud log settings |
| A.5.34 | Privacy and PII | Are personal data protection requirements met? | Privacy records, DPAs, processing register | privacy lead | — |
| A.5.35 | Independent review | Is the security approach reviewed independently at intervals? | External audit or review reports | ISMS manager | — |
| A.5.36 | Compliance with policies | Do managers check compliance with security policies? | Compliance checks, results | ISMS manager | Pion reviews |
| A.5.37 | Documented operating procedures | Are operating procedures documented and available? | Runbooks | platform lead | — |

## Annex A 6: People controls

| Ref | Topic | Ask | Typical evidence | Who to ask | Pion tools |
| --- | --- | --- | --- | --- | --- |
| A.6.1 | Screening | Are candidates screened before joining, in proportion to the risk? | Background check records for a sample of joiners | HR | — |
| A.6.2 | Terms of employment | Do contracts state security responsibilities? | Contract template, signed samples | HR | — |
| A.6.3 | Awareness and training | Is security training given and completed? | Training completion records | HR | Proofpoint |
| A.6.4 | Disciplinary process | Is there a disciplinary process for security breaches? | Process document | HR | — |
| A.6.5 | After termination or change | Do responsibilities continue after leaving, and are they communicated? | Exit documents | HR | — |
| A.6.6 | Confidentiality agreements | Are NDAs signed and reviewed? | Signed NDAs for a sample | HR | — |
| A.6.7 | Remote working | Are there rules and protections for remote work? | Remote working policy, device and VPN or zero-trust settings | IT admin | endpoint tools, Cloudflare Zero Trust |
| A.6.8 | Event reporting | Can staff report security events easily, and do they? | Reporting channel, reported events | security lead | Proofpoint reported phishing |

## Annex A 7: Physical controls

| Ref | Topic | Ask | Typical evidence | Who to ask | Pion tools |
| --- | --- | --- | --- | --- | --- |
| A.7.1 | Physical perimeters | Are secure areas defined and protected? | Site plans | facilities | cloud provider certificates |
| A.7.2 | Physical entry | Is entry controlled and logged? | Badge system records, visitor logs | facilities | — |
| A.7.3 | Securing offices and facilities | Are offices and rooms secured? | Site inspection | facilities | — |
| A.7.4 | Physical monitoring | Are premises monitored for unauthorised access? | CCTV and alarm records | facilities | — |
| A.7.5 | Physical and environmental threats | Is protection against fire, flood and similar threats in place? | Facility assessments | facilities | provider reports |
| A.7.6 | Working in secure areas | Are there rules for working in secure areas? | Procedures | facilities | — |
| A.7.7 | Clear desk and clear screen | Are clear desk and screen lock rules defined and enforced? | Policy, screen lock settings | IT admin | endpoint and identity device policies |
| A.7.8 | Equipment siting | Is equipment placed and protected to reduce risk? | Site inspection | facilities | — |
| A.7.9 | Assets off-premises | Are devices outside the office protected? | Device encryption and management settings | IT admin | endpoint tools; Entra (Intune) |
| A.7.10 | Storage media | Is removable media controlled through its life cycle? | USB policies, media register | IT admin | endpoint tools |
| A.7.11 | Supporting utilities | Are power and other utilities protected? | Facility records | facilities | provider reports |
| A.7.12 | Cabling security | Is cabling protected? | Facility records | facilities | — |
| A.7.13 | Equipment maintenance | Is equipment maintained? | Maintenance records | facilities | — |
| A.7.14 | Secure disposal or re-use | Is data removed before equipment is disposed of or reused? | Wipe and destruction certificates | IT admin | endpoint tools |

## Annex A 8: Technological controls

| Ref | Topic | Ask | Typical evidence | Who to ask | Pion tools |
| --- | --- | --- | --- | --- | --- |
| A.8.1 | User endpoint devices | Are endpoints managed, encrypted, patched and protected? | Device inventory with compliance state | IT admin | CrowdStrike, Defender, SentinelOne; Entra (Intune) |
| A.8.2 | Privileged access | Are privileged rights restricted, approved and reviewed? | Admin role holders, reviews, just-in-time settings | IT admin | identity and cloud tools |
| A.8.3 | Information access restriction | Is access to information restricted by policy? | Permission settings, external sharing | IT admin | cloud tools, Google Workspace, Entra |
| A.8.4 | Access to source code | Is access to source code restricted and logged? | Repository permissions, audit logs | engineering lead | GitHub |
| A.8.5 | Secure authentication | Is authentication strong, with MFA where needed? | MFA enforcement, sign-in policies | IT admin | Okta, Entra, Google Workspace, Duo |
| A.8.6 | Capacity management | Is capacity monitored and planned? | Capacity metrics | platform lead | Grafana, cloud tools |
| A.8.7 | Protection against malware | Is malware protection deployed and monitored? | Endpoint coverage, detections | IT admin | endpoint tools; Proofpoint for email |
| A.8.8 | Technical vulnerabilities | Are vulnerabilities found, assessed and fixed in time? | Scan results, remediation times, pen tests | security operations | Tenable, Wiz, cloud tools |
| A.8.9 | Configuration management | Are secure configurations defined, applied and monitored? | Baselines, drift findings | platform lead | Wiz, cloud tools; Linux computers and SSH for host configuration |
| A.8.10 | Information deletion | Is information deleted when no longer required? | Lifecycle rules, deletion records | platform lead | cloud tools |
| A.8.11 | Data masking | Is data masked where the policy requires? | Masking configuration | engineering lead | — |
| A.8.12 | Data leakage prevention | Are leakage prevention measures applied? | DLP policies, alerts | IT admin | Google Workspace, Entra, endpoint tools |
| A.8.13 | Information backup | Are backups taken, protected and tested? | Backup jobs, restore tests | platform lead | cloud tools |
| A.8.14 | Redundancy | Is there enough redundancy for availability needs? | Multi-zone or multi-region settings | platform lead | cloud tools |
| A.8.15 | Logging | Are activities, exceptions and events logged, protected and retained? | Log sources, retention, integrity settings | platform lead | SIEM tools, AWS CloudTrail, Google Cloud logs |
| A.8.16 | Monitoring activities | Are networks, systems and applications monitored for anomalies? | Alert rules, alerts handled | security operations | SIEM and endpoint tools |
| A.8.17 | Clock synchronisation | Are clocks synchronised to an approved source? | NTP configuration | platform lead | Linux computers and SSH |
| A.8.18 | Privileged utility programs | Is use of privileged utilities restricted? | Endpoint policies | IT admin | endpoint tools |
| A.8.19 | Software installation | Is software installation on operational systems controlled? | Allow lists, deployment pipelines | IT admin | endpoint tools; GitHub |
| A.8.20 | Network security | Are networks secured and managed? | Network rules, segmentation | platform lead | cloud tools, Cloudflare |
| A.8.21 | Network services | Are the security of network services defined and monitored? | Service agreements, settings | platform lead | Cloudflare |
| A.8.22 | Network segregation | Are networks segregated by trust level? | VPC and subnet design, rules | platform lead | cloud tools |
| A.8.23 | Web filtering | Is access to external websites filtered? | Filtering policies | IT admin | Cloudflare Zero Trust |
| A.8.24 | Cryptography | Are cryptography and key management rules defined and applied? | Encryption settings, key rotation, TLS | platform lead | cloud tools, Cloudflare |
| A.8.25 | Secure development life cycle | Are secure development rules applied? | SDLC policy, pipeline checks | engineering lead | GitHub |
| A.8.26 | Application security requirements | Are security requirements set for applications? | Requirement documents | engineering lead | — |
| A.8.27 | Secure architecture | Are secure engineering principles defined and applied? | Architecture standards, design reviews | engineering lead | — |
| A.8.28 | Secure coding | Are secure coding practices applied? | Code scanning results, review practice | engineering lead | GitHub |
| A.8.29 | Security testing | Is security tested in development and before acceptance? | Test results, pen test reports | engineering lead | GitHub |
| A.8.30 | Outsourced development | Is outsourced development directed and monitored? | Contracts, reviews | engineering lead | — |
| A.8.31 | Separate environments | Are development, test and production separated? | Account or project separation, access differences | platform lead | cloud tools |
| A.8.32 | Change management | Are changes controlled through a defined process? | Reviewed and approved changes, branch protection | engineering lead | GitHub, Vercel, cloud audit logs |
| A.8.33 | Test information | Is test data selected and protected, and is production data kept out of tests? | Test data policy | engineering lead | — |
| A.8.34 | Protection during audit testing | Are audit tests planned so they don't disrupt operations? | Audit plans with agreed access | ISMS manager | Pion investigation scope |

## Certification readiness

- Certification has two stages. Stage 1 reviews the documented ISMS: the "Doc" rows and the SoA. Stage 2 checks that the ISMS operates, by sampling evidence across the Annex A controls and clauses 4–10.
- Certification bodies normally expect at least one completed internal audit and one management review, with their corrective actions, before stage 2. Record whether these exist and are dated.
- A certificate counts only if the certification body is accredited by an IAF member, such as UKAS or ANAB. Note which body the organisation uses.
- For each sampled control, record how the sample was chosen, the period it covers and the evidence identifiers. A technical configuration sample does not show conformity for the whole organisation.
- **Sampling.** ISO 27001 sets no sample sizes, and the certification body chooses its own, so agree them with the champion. A practical starting point is 2–3 records for each yearly activity, such as risk assessments, internal audit findings traced to closure and supplier reviews. Take 5–10 for each frequent process, such as joiners, leavers, access changes, changes and incidents, spread across the period. Take more where the population is large or the last audit found problems.
- **Freshness.** Certification bodies expect the ISMS to be in operation, normally for about three months before stage 2, and records to be current. The risk assessment, Statement of Applicability, policy reviews, internal audit and management review each need a dated instance within the last 12 months. The SoA's version must match the current risk treatment plan.

## Common pitfalls

What certification audits most often find. Check for these first.

- **4.1, 4.2** Context and interested parties listed once and never revisited. Nothing records whether climate change was considered.
- **4.3** The scope statement leaves out systems, sites or teams that the tools show handle in-scope information.
- **6.1.2, 8.2** Risk criteria are not defined, so scores can't be compared between assessments, or the assessment was not repeated after a significant change.
- **6.1.3** The Statement of Applicability excludes controls without a reason, includes controls with no implementation status, or doesn't match the risk treatment plan. Risk owners never approved the residual risk.
- **6.2** Objectives can't be measured, or nobody has measured them.
- **7.2, 7.3** Competence is required for security roles but there is no evidence of it. Training completion is not tracked.
- **7.5** Documents with no version, approval or review date, or several conflicting copies.
- **9.1** Metrics collected without anyone analysing or acting on them.
- **9.2** No complete internal audit before stage 2. Internal auditors audit their own work. The programme never reaches the Annex A controls.
- **9.3** The management review minutes don't cover every required input, or record no decisions.
- **10.2** Corrective actions fix the symptom without a root cause, or are closed without a check that they worked.
- **A.5.9** The asset inventory is out of date compared with what cloud and endpoint tools actually find.
- **A.5.18, A.5.16** Leavers keep access. Periodic access reviews are missing or have no outcome recorded.
- **A.5.19–A.5.22** The supplier register misses services the organisation actually uses, such as third-party apps granted access in the identity provider.
- **A.5.24–A.5.27** Incidents handled informally, with no record or lessons learned.
- **A.8.8** Vulnerabilities older than the organisation's own deadline.
- **A.8.13** Backups never restored in a test.
- **A.8.15, A.8.16** Logs kept but never reviewed, or kept for less time than the policy states.
