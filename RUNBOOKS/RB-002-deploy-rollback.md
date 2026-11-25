# RB-002 - Deploy rollback to last green

**Status: DRAFT - validate by hand before L3-lite eligibility.**

- **Trigger**: Sentry error spike within 2 hours of a production deploy.
- **Preconditions**: previous green deploy identified (CI run + image tag);
  the failing deploy linked to a ticket.
- **Steps**:
  1. Confirm the correlation: error spike begins after deploy timestamp.
  2. Re-run the GitHub Actions production workflow for the service with the
     previous green ref [FILL: exact workflow dispatch procedure at init].
  3. Watch the healthcheck and error rate for 10 minutes.
- **Verification**: error rate returns to baseline; the rolled-back version
  serves traffic (version endpoint or build hash).
- **Rollback of the rollback**: none - if the previous green also fails, this
  is a human incident immediately.
- **Limits**: once per incident; never roll back across a schema migration;
  always opens an incident file and an `ATTENTION.md` entry afterward.
