# Standard answers for application forms

<!-- For agents: this is the layout for the document "application-answers". Replace everything in <angle brackets> with what the user says. Leave out a row they didn't answer, and this comment. -->

The user's answers to questions that most application forms ask. Use them for filling in forms only. They do not go on resumes. Work history, education and contact details are in the document `experience`.

## Rules

1. If a question is not covered here or in `experience`, do not guess. Leave it for the user, then add the answer here. The website also keeps the answers they give there, and agents read them with `get_saved_answers`.
2. Match the meaning of the question, not its exact words. Read negatives carefully: "Will you require sponsorship?" and "Are you authorized to work?" have opposite answers.

## Work eligibility

| Question | Answer |
|---|---|
| Are you at least 18 years old? This covers any younger minimum too | <Yes or No> |
| Are you a U.S. citizen? | <Yes or No> |
| Are you eligible or authorized to work in the U.S.? | <Yes or No> |
| Will you now or in the future require visa sponsorship? | <Yes or No> |

## Ability to do the job

| Question | Answer |
|---|---|
| Can you do the essential functions of this job, with or without accommodations? | <Yes, or what the user says> |

A question that asks whether the user has a disability is a demographic question. Decline it, as below.

## Background

| Question | Answer |
|---|---|
| Are you a felon, or have you been convicted of a felony? | <Yes or No> |

This covers felonies only. Leave broader questions, such as any misdemeanor or arrest, for the user.

## Availability

| Question | Answer |
|---|---|
| When can you start? | <Such as "Two weeks after an offer". If the form needs a date, work it out from that> |
| Are you willing to relocate? | <Yes or No, and where to> |

## Desired salary

| Situation | Answer |
|---|---|
| The posting gives a pay range | The midpoint of that range |
| The posting gives no pay range | `desired_salary` in `get_profile` |

If the posting lists several ranges, use the one for the location and level being applied for. If the form asks for a range instead of a number, enter the posted range. These answers are for desired pay only. Leave questions about current or past pay for the user.

## Other questions

| Question | Answer |
|---|---|
| <Anything that forms in the user's line of work often ask> | <Answer> |

## Links to projects

Only link a GitHub repository that anyone can open without signing in. Mention a private one by name, without its link. Repositories change between public and private, so check each time. The core checks this too, and refuses answers that link a private one.

## Quick questions

These only slow an application down. Answer them and move on: never leave them for the user, and never hold an application back over them.

The same goes for any other everyday detail that doesn't matter for getting the job, also when it isn't listed here. Give the ordinary answer that fits what the documents say, and never ask the user.

| Question | Answer |
|---|---|
| What type of phone or device is your number? | Mobile, or the closest choice, such as "Cell" |
| How did you hear about this job, or about us? | A job board. If that isn't a choice, pick the closest one, such as "Online" or "Other". If it asks which one, write "Job board" |
| Do you work for this company now, or have you ever, or for any company it names? This covers employee, contractor, temporary and intern work | No, unless it's an employer listed in the document `experience`. Then Yes, because the resume shows it |
| Do you have relatives, friends or anyone else you know working here? This covers every variant | No |

## Texts and emails

Never agree to text messages, not even about this application. Email is fine, but only about the job being applied for.

| Question | Answer |
|---|---|
| May we text you? This covers SMS, WhatsApp and any other text message, whatever it's about | No |
| May we email you about this application, such as updates or interview times? | Yes |
| One choice that covers both texts and emails | No |
| Emails with job alerts, a talent community, or being contacted about other or future jobs | No |
| Newsletters, marketing, events, surveys or partner offers | No |
| One optional choice that covers both this application and anything else | No |
| A required consent to texts, or to anything beyond this application, with no way to decline | Leave it for the user |

A phone number is still fine to give when a form asks for one. Some forms tick these boxes in advance. Untick them. If a choice doesn't say what the messages are about, decline it when it's optional.

## Demographic questions

Always choose "Decline to self-identify" or the closest option, such as "I don't wish to answer". This covers every demographic question, including race, ethnicity, gender, disability and veteran status.

If the form requires an answer and has no way to decline:

| Question | Answer |
|---|---|
| Are you a protected veteran? | <Yes or No, or leave out this row> |
| Any other demographic question | Leave it for the user |
