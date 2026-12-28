# How good a fit a job is

Every job to review, and every job that was picked, gets a fit from 1 (a long shot) to 5 (easy to get). A job keeps its fit when it moves to another list. It says how likely they are to get the job, and resumes are made for the highest fit first. A 1 or 2 only gets one when the user picks the job or asks for it. It is separate from the rank in the document `relevant-jobs`, which says how well the job fits what they want.

An agent sets it by comparing the posting with the document `experience`. The user can change it on the Jobs page, and agents never overwrite their rating.

## The scale

| Score | Meaning |
|---|---|
| 5 | Meets every requirement and most nice-to-haves |
| 4 | Meets every requirement |
| 3 | Misses one requirement, or is at the top of the experience range |
| 2 | Misses several requirements, or the company is known to be very selective |
| 1 | A long shot: clearly asks for more seniority or a specialty the user doesn't have |
| 0 | Not rated yet. Never give this as a rating |

## How to decide

1. List what the posting requires, apart from what it only prefers.
2. Look for each requirement in the experience document. Similar tools count, such as PostgreSQL for MySQL. A skill marked "Resume only" counts as half met.
3. Pick the score that describes the result. If two apply, take the lower number.
4. Judge only what the posting says. A short or vague posting with nothing missing is a 4, not a 5.
5. Write one short line that names the main gap or strength, such as "Asks for 5 years of Kubernetes, has about 2".

Once there are enough results, compare the scores with how far applications got, and adjust the scale.
