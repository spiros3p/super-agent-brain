# RB-002 - Deploy rollback to last green

**Status: DRAFT - validate by hand before L3-lite eligibility.**

- **Trigger**: Sentry error spike within 2 hours of production deploy.
- **Preconditions**: identify previous green deploy (CI run + image tag); link failing deploy to ticket.
- **Steps**:
  1. Confirm correlation: spike starts after deploy timestamp.
  2. Re-run GitHub Actions production workflow for service with
     previous green ref (populate during SETUP.md: exact workflow dispatch procedure).
  3. Watch healthcheck + error rate for 10 minutes.
- **Verification**: error rate returns to baseline; rolled-back version serves traffic (version endpoint or build hash).
- **Rollback of the rollback**: none - if previous green also fails, declare human incident immediately.
- **Limits**: once per incident; never roll back across schema migration; always open incident file and `ATTENTION.md` entry afterward.
