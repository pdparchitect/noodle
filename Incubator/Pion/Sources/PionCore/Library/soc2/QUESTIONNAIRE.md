# SOC 2 evidence questionnaire

One row per Trust Services criterion, so nothing in scope is skipped. The questions and evidence lists are Pion's own wording, keyed to the criterion numbers of the AICPA 2017 Trust Services Criteria (revised points of focus, 2022). They are not the criteria text: read the organisation's copy, or the free AICPA download under Sources, for the exact wording and points of focus.

How to use it:

- Security (CC1–CC9) is always in scope. Add Availability, Confidentiality, Processing Integrity and Privacy only when the agreed scope includes them.
- The organisation's own control matrix comes first. Map each of its controls to the criteria here. A criterion with no control mapped to it is a gap to raise, not a row to skip.
- "Who to ask" names the usual role to request the evidence from; confirm the actual person with the champion, since small organisations combine roles. "Pion tools" names what can collect or check it; "—" means only a person can supply it. Record supplied documents as evidence too, naming who supplied them and when.
- Type 1 needs design evidence as of one date. Type 2 also needs proof the control operated throughout the review period, drawn from samples.

## CC1 Control environment

| Ref | Topic | Ask | Typical evidence | Who to ask | Pion tools |
| --- | --- | --- | --- | --- | --- |
| CC1.1 | Integrity and ethical values | Is there a code of conduct, do staff and contractors acknowledge it, and how are breaches handled? | Code of conduct, signed acknowledgements for sampled joiners, disciplinary records | HR | — |
| CC1.2 | Board oversight | Who oversees security independently of management, and how often do they review it? | Board or committee minutes covering security, charter | top management | — |
| CC1.3 | Structure and authority | Who is responsible for security, and are the reporting lines written down? | Org chart, role descriptions, security owner appointment | top management, HR | — |
| CC1.4 | Competence | How are people hired, screened, trained and assessed for their roles? | Background-check records, security training completion, performance reviews for a sample | HR | — |
| CC1.5 | Accountability | How are people held to their security responsibilities? | Reviews, objectives, disciplinary policy, records of enforcement | HR | — |

## CC2 Communication and information

| Ref | Topic | Ask | Typical evidence | Who to ask | Pion tools |
| --- | --- | --- | --- | --- | --- |
| CC2.1 | Quality information | What information do controls depend on, and how is it kept complete and accurate? | System inventory, data-flow diagrams, report and query definitions | security lead | cloud tools for inventory |
| CC2.2 | Internal communication | How are policies, responsibilities and changes communicated, and how do staff report concerns? | Policy portal, onboarding material, whistleblowing or reporting channel | security lead | Google Workspace or Entra for groups |
| CC2.3 | External communication | How are customers told about commitments, incidents and changes, and how do they report issues? | Terms, security page, status page, customer notification records | support or product lead | public website |

## CC3 Risk assessment

| Ref | Topic | Ask | Typical evidence | Who to ask | Pion tools |
| --- | --- | --- | --- | --- | --- |
| CC3.1 | Objectives | Are the service commitments and system requirements defined clearly enough to assess risks against? | Service commitments, SLAs, contracts, system description | product lead | — |
| CC3.2 | Risk identification | Is there a risk register covering the system, including suppliers, with a dated review? | Risk methodology, register with owners, review evidence | security lead | — |
| CC3.3 | Fraud risk | Has the assessment considered fraud, misuse of access and override of controls? | Fraud entries in the register, related controls | security lead, finance | — |
| CC3.4 | Significant change | How are changes to the business, technology or suppliers fed back into the risk assessment? | Change-triggered risk reviews, new-system assessments | security lead | — |

## CC4 Monitoring activities

| Ref | Topic | Ask | Typical evidence | Who to ask | Pion tools |
| --- | --- | --- | --- | --- | --- |
| CC4.1 | Evaluations | How does the organisation check that controls keep working: internal audit, control self-tests, automated monitoring? | Internal audit reports, control test results, compliance dashboards | security lead or internal auditor | cloud and identity tools for automated checks |
| CC4.2 | Deficiencies | How are control failures reported, owned and tracked to closure? | Deficiency log, remediation tickets, management sign-off | security lead | — |

## CC5 Control activities

| Ref | Topic | Ask | Typical evidence | Who to ask | Pion tools |
| --- | --- | --- | --- | --- | --- |
| CC5.1 | Control selection | How were controls chosen to address the assessed risks? | Risk-to-control mapping, control matrix | security lead | — |
| CC5.2 | Technology controls | Which general IT controls cover infrastructure, access, change and operations? | Control matrix entries, configuration baselines | platform lead | cloud tools |
| CC5.3 | Policies and procedures | Are policies approved, versioned, reviewed at least yearly and put into practice? | Policy set with approval dates, review history, procedures | security lead | — |

## CC6 Logical and physical access

| Ref | Topic | Ask | Typical evidence | Who to ask | Pion tools |
| --- | --- | --- | --- | --- | --- |
| CC6.1 | Access security | Is access to in-scope systems through central identity with MFA, and are assets and data inventoried and encrypted? | SSO and MFA settings, list of users without MFA, asset inventory, encryption and key settings | IT admin | Okta, Entra, Google Workspace, Duo; AWS, Google Cloud, Azure |
| CC6.2 | New access | Is each new account approved before it is created, and are external and service accounts covered? | Population of accounts created in the period, approvals for a sample | IT admin | identity tools for the population; approvals from tickets |
| CC6.3 | Changing and removing access | Is access removed promptly on leaving, reviewed periodically, least privilege and separation of duties enforced? | Leaver list against disable dates, quarterly access reviews, admin role holders | IT admin, HR | identity and cloud tools, against HR's leaver list |
| CC6.4 | Physical access | Who can enter offices and data centres, and is that reviewed? | Badge lists and reviews; cloud provider SOC 2 for data centres | facilities | provider reports |
| CC6.5 | Asset disposal | Are data and devices securely wiped or destroyed when retired? | Disposal certificates, wipe records, device retirement list | IT admin | endpoint tools for retired devices |
| CC6.6 | External threats | How are boundaries protected: firewalls, WAF, exposed services, remote access? | Security groups, public endpoints, WAF rules, VPN or zero-trust settings | platform lead | AWS, Google Cloud, Azure, Cloudflare; Shodan, Censys for exposure |
| CC6.7 | Data in transit and movement | Is data encrypted in transit and are removable media, sharing and transfers restricted? | TLS configuration, external sharing settings, DLP or USB policies | IT admin | Cloudflare, cloud tools, Google Workspace, Entra; endpoint tools |
| CC6.8 | Malicious software | Is endpoint protection deployed on every in-scope device and are unauthorised installs prevented? | Device coverage against inventory, prevention policies, detections handled | IT admin | CrowdStrike, Defender, SentinelOne |

## CC7 System operations

| Ref | Topic | Ask | Typical evidence | Who to ask | Pion tools |
| --- | --- | --- | --- | --- | --- |
| CC7.1 | Configuration and vulnerabilities | Are configurations baselined and drift detected, and are vulnerabilities scanned and fixed within set times? | Scan results across the period, remediation times against policy, pen test report and retest | platform lead | Tenable, Wiz, cloud tools |
| CC7.2 | Monitoring | Are logs collected from in-scope systems, kept for the agreed time and alerted on? | Log sources and retention, alert rules, alerts raised in the period | security operations | Splunk, Elastic, Sentinel, Sumo Logic; AWS CloudTrail, Google Cloud logs |
| CC7.3 | Event evaluation | How are alerts triaged and decided to be incidents or not? | Triage records for sampled alerts, runbooks | security operations | SIEM and endpoint tools |
| CC7.4 | Incident response | Is there a tested incident response plan, and were real incidents handled by it? | Plan, tabletop exercise record, incident tickets and post-mortems | security lead | Pion's own closed Investigations |
| CC7.5 | Recovery | How does the organisation recover from incidents and learn from them? | Recovery records, lessons learned, follow-up actions | security lead | — |

## CC8 Change management

| Ref | Topic | Ask | Typical evidence | Who to ask | Pion tools |
| --- | --- | --- | --- | --- | --- |
| CC8.1 | Changes | Are changes to code and infrastructure authorised, reviewed, tested and approved before production, with emergency changes covered? | Branch protection and rulesets, population of merged changes with reviewer, deploy records, infrastructure-as-code changes | engineering lead | GitHub; Vercel; cloud audit logs |

## CC9 Risk mitigation

| Ref | Topic | Ask | Typical evidence | Who to ask | Pion tools |
| --- | --- | --- | --- | --- | --- |
| CC9.1 | Business disruption | Are business continuity arrangements and insurance in place for the identified risks? | BCP, cyber insurance policy | finance, top management | — |
| CC9.2 | Vendors and partners | Are suppliers assessed before onboarding and reviewed during the period, including their SOC reports? | Vendor inventory, risk ratings, SOC reports and bridge letters, contracts with security terms | vendor owner | identity tools for third-party app grants |

## Availability (A1), if in scope

| Ref | Topic | Ask | Typical evidence | Who to ask | Pion tools |
| --- | --- | --- | --- | --- | --- |
| A1.1 | Capacity | Is capacity monitored and planned against commitments? | Capacity dashboards, scaling settings, alerts | platform lead | Grafana, cloud tools |
| A1.2 | Backup and environment | Are backups taken, protected and monitored, with redundancy for critical components? | Backup schedules and job history, retention, replicas across zones | platform lead | AWS, Google Cloud, Azure |
| A1.3 | Recovery testing | Has recovery been tested against recovery objectives in the period? | Restore test records, DR exercise report | platform lead | — |

## Confidentiality (C1), if in scope

| Ref | Topic | Ask | Typical evidence | Who to ask | Pion tools |
| --- | --- | --- | --- | --- | --- |
| C1.1 | Identify and protect | Is confidential information classified and protected according to its class? | Classification policy, labelled data stores, access restrictions | security lead | cloud and Google Workspace sharing settings |
| C1.2 | Disposal | Is confidential information deleted when no longer needed, as committed? | Retention schedule, deletion records, customer offboarding records | platform lead | cloud lifecycle rules |

## Processing integrity (PI1), if in scope

| Ref | Topic | Ask | Typical evidence | Who to ask | Pion tools |
| --- | --- | --- | --- | --- | --- |
| PI1.1 | Processing definitions | Are the data processed and its specifications defined and communicated? | Data definitions, API specs | engineering lead | — |
| PI1.2 | Inputs | Are inputs validated for completeness and accuracy? | Validation rules, rejected-input reports | engineering lead | Sentry for errors |
| PI1.3 | Processing | Is processing monitored so errors are detected and corrected? | Job monitoring, reconciliation reports | engineering lead | Grafana, Sentry |
| PI1.4 | Outputs | Are outputs complete, accurate and delivered only to intended recipients? | Output reconciliations, delivery logs | engineering lead | — |
| PI1.5 | Storage | Are stored inputs, items in process and outputs protected and kept as specified? | Storage controls, retention | engineering lead | cloud tools |

## Privacy (P1–P8), if in scope

| Ref | Topic | Ask | Typical evidence | Who to ask | Pion tools |
| --- | --- | --- | --- | --- | --- |
| P1.1 | Notice | Is there a privacy notice covering what is collected and why? | Privacy notice and its history | privacy lead | public website |
| P2.1 | Choice and consent | Are people given choices and is consent recorded where needed? | Consent records, preference settings | privacy lead | — |
| P3.1 | Collection | Is personal data collected only for stated purposes? | Data inventory, records of processing | privacy lead | — |
| P3.2 | Explicit consent | Is explicit consent obtained where required? | Consent capture records | privacy lead | — |
| P4.1 | Use | Is personal data used only for the stated purposes? | Processing records, access restrictions | privacy lead | — |
| P4.2 | Retention | Is personal data kept no longer than committed? | Retention schedule and evidence of enforcement | privacy lead | cloud lifecycle rules |
| P4.3 | Disposal | Is personal data securely disposed of? | Deletion records | privacy lead | — |
| P5.1 | Access requests | Can people get access to their data, and were requests in the period answered in time? | Request log with response times | privacy lead | — |
| P5.2 | Corrections | Can people correct their data, and is that passed on to others who hold it? | Correction request records | privacy lead | — |
| P6.1 | Disclosure | Is personal data shared with third parties only as notified and consented? | Subprocessor list, data processing agreements | privacy lead | — |
| P6.2 | Authorised disclosures | Are disclosures recorded? | Disclosure records | privacy lead | — |
| P6.3 | Unauthorised disclosures | Are breaches and unauthorised disclosures recorded? | Breach register | privacy lead | Pion Investigations |
| P6.4 | Third-party commitments | Do vendors commit to privacy terms, and is that checked? | DPAs, vendor reviews | privacy lead | — |
| P6.5 | Vendor notification | Must vendors report incidents involving personal data? | Contract clauses, received notices | privacy lead | — |
| P6.6 | Breach notification | Are affected people and regulators notified when required? | Notification records, breach procedure | privacy lead | — |
| P6.7 | Accounting of disclosures | Can people learn who their data was shared with? | Disclosure reports | privacy lead | — |
| P7.1 | Data quality | Is personal data kept accurate and complete? | Quality checks, correction processes | privacy lead | — |
| P8.1 | Complaints | Are privacy enquiries and complaints handled and resolved? | Complaint log, resolutions | privacy lead | — |

## Across all criteria

- **Population.** For every sampled control, record how the population was produced: the tool, the query and the time it was run, so it can be reproduced. Show it is complete, for example by matching the account count to the HR headcount or the change count to the deploy history. Auditors test this "information produced by the entity".
- **Sampling.** The auditor decides sample sizes; agree them before collecting. A common starting point is 1 sample for annual controls, 2 for quarterly, 2–5 for monthly, 5–15 for weekly, 20–40 for daily and 25–60 for controls that run many times a day. Pick samples at random across the whole period and record how they were chosen.
- **Subservice organisations.** List the providers the system relies on, such as AWS, Google Cloud or Cloudflare. For each, collect its latest SOC 2 report and a bridge letter covering any gap to the review period. Record whether it is carved out or included, and which controls it expects the customer to run (complementary user entity controls).
- **Freshness.** Evidence must fall inside the review period, or be as of the Type 1 date. A screenshot needs its date and source visible, and a configuration export needs its collection time. Yearly activities need a dated instance inside the period: policy review, risk assessment, security training, penetration test, recovery test, incident response exercise and vendor reviews. Quarterly controls, such as access reviews, need one for every quarter the period covers. A policy approved before the period still counts if a review inside it is recorded.

## Common pitfalls

What readiness reviews and auditors most often find. Check for these first.

- **CC1.1, CC1.4** Policy acknowledgements, background checks or training missing for contractors, or for people who joined early in the period.
- **CC1.2** The board never discussed security, or the minutes don't show it.
- **CC3.2** The risk register exists but has no review date in the period, no owners or no link to controls.
- **CC4.2** Deficiencies found by monitoring were never tracked to closure.
- **CC5.3** Policies say one thing and practice another, for example a stated 24-hour leaver deadline met by nobody.
- **CC6.1** MFA enforced for staff but not for break-glass, service or vendor accounts, or not on the cloud provider's root account.
- **CC6.2** Accounts created outside the approval process, often by admins directly in the cloud console.
- **CC6.3** Leavers disabled days or weeks after their last day. Access reviews signed off without any changes being made, or with removals that never happened.
- **CC7.1** Vulnerabilities older than the policy's own deadline, or a penetration test whose findings were never retested.
- **CC7.2** Logs collected but kept for less time than the policy states, or alerts nobody responds to.
- **CC7.4** The incident response plan was never exercised in the period.
- **CC8.1** Branch protection that admins can bypass, merges without a second reviewer, or emergency changes with no review afterwards.
- **CC9.2** Vendor SOC reports collected without anyone reading the exceptions, or without checking the customer controls they expect.
- **A1.2, A1.3** Backups taken but never restored in a test.
- **Population** The population was taken from a list that misses people or systems, such as a single identity provider when some apps have local accounts.
