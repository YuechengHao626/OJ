# OpenJudge tests

This directory contains API checks and k6 load scenarios for the cloud deployment. The [project README](../../README.md) describes the live architecture and deployment.

## Current 1,000-user scenario

[`k6_1000_burst.js`](k6_1000_burst.js) creates and logs in distinct users during setup, then starts one code submission per user. It records submission acceptance, submit response time, and time until a completed verdict appears in 10-second result polling. It does not open 1,000 SSE streams.

```bash
cd OpenJudge
k6 run -e BASE_URL=http://YOUR_ALB_ADDRESS -e TEST_PASSWORD=YOUR_TEST_PASSWORD test/k6_1000_burst.js
```

Use `-e USERS=3` for a small smoke run. The full run creates 1,000 accounts and 1,000 submissions in the target database. The [7 December 2026 report](results/k6_1000_2026-12-07.md) and [sanitized k6 summary](results/k6_1000_2026-12-07.json) contain the measured results.

## API checks

`test_basic.py`, `test_judge_integration.py`, and `test_validation.py` cover authentication, submissions, verdicts, ownership, and parameter validation. `auth_helper.py` supports authenticated requests. These older scripts and `test.sh` still contain the retired ALB address; set their target to your deployment before running them. Their presence in the repository is not a claim that they passed the current 1,000-user run.

`k6_performance_test.js` and `run_performance_test.sh` are older general load-test tools. Use `k6_1000_burst.js` for the documented simultaneous-submission result.
