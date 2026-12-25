# What counts as a relevant job

<!-- For agents: this is the layout for the document "relevant-jobs". Replace everything in <angle brackets> with what the user says. Leave out rows and
lines that don't apply, and this comment. Keep the "##" headings. -->

This document decides which postings the user should apply to.

**Pay, years of experience, places, work modes and the titles to look for are in the profile**, on the website's About me page. Agents read them with `get_profile`. That profile wins wherever this document differs.

## Relevant roles

Judge a posting by the work it describes, because titles vary between companies.

### <Kind of work>

<One or two sentences on what the work is.>

Typical titles: <the usual titles, separated by commas>.

## Requirements

| Criterion | Accept | Reject |
|---|---|---|
| Level | <Such as "Mid-level", or a requirement that overlaps `years_min` to `years_max`> | <Such as internships, or jobs that ask for 10 or more years> |
| Pay | A yearly range that overlaps `pay_min` to `pay_max`. For hourly pay, count 2,080 hours a year | A maximum below `pay_min` |
| Work mode | Any listed in `workplaces` | Any other |
| Location | Remote and open to US residents, or on-site or hybrid anywhere in the US. If `anywhere_in_us` is false, on-site and hybrid jobs must be in or near one of `preferred_places` | On-site or hybrid outside the US, or remote but closed to US residents |
| Management | <Whether jobs that are mostly managing people count> | <The opposite> |
| Licenses | <Those the user has> | Jobs that need one the user doesn't have on the first day |

The profile's `notes` hold anything else the user wants. Follow them like the rules here.

## Not relevant

- <What the user doesn't want: duties, hours, kinds of companies>
- Unpaid or commission-only work
- Postings that name no employer and no recruiter, or that ask for payment

## How to decide

1. Reject the posting if it hits anything in the Reject column or the Not relevant list.
2. Reject it if the work fits none of the relevant roles.
3. Treat missing information as unknown, not as a mismatch. A posting with no salary can still be accepted.
4. Don't reject over a missing skill alone. Reject only when the job centers on something the user has no experience in.
5. Accept everything else, and rank it.

## Ranking

Apply in this order when there are more accepted jobs than applications to send that day:

1. <The jobs the user wants most>
2. <The next best>
3. <Other relevant jobs>

Within each group, put remote jobs and jobs in a preferred place first when the profile prefers them, then newer postings.
