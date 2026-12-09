# Application update handoff

This Cloud Run job reads the **Application Updates** tab (ID 104211) of Career Hub Gmail Handoff and stages eligible **Needs review** rows as Salesforce Application Update records. It never writes to Sheets, Gmail, Job Applications or approval fields. Approval still happens in Salesforce.

The default execution is read-only, and checks the tab and headers before validating rows. With `--apply`, the worker inserts each row and relies on the unique Gmail source key to skip already staged records. It does not upsert. A conflicting duplicate in the sheet is skipped. An interruption after some inserts can be retried without overwriting those records. The job reports counts; it does not log email bodies, notes or secrets.

## Configure and verify

1. Use the existing Cloud Run runtime identity and Sheets service account if they already have the documented access. The runtime needs permission to mint a token for the Sheets identity; the Sheets identity needs access to the spreadsheet. The job requests a read-only Sheets token. Keep it separate from the intake job.
2. Deploy the Salesforce `Career_Hub_Update_Stager` permission set from this branch after deploying Application Update Review. Assign it to the Salesforce External Client App run-as user. This grants create/read on Application Updates only, with write access to source fields. Ensure the reviewer can see records created by that user through Salesforce sharing. Do not grant stage or audit-field write access to the integration identity.
3. Deploy a new Cloud Run **Job**, using this directory as its build source and one task. Set `SHEET_ID`, `SHEETS_SERVICE_ACCOUNT`, and `SF_LOGIN_URL` to the actual spreadsheet ID, Sheets identity, and Salesforce development org My Domain. Bind `SF_CLIENT_ID` and `SF_CLIENT_SECRET` from Secret Manager for the authorized Salesforce integration. Use a separately scoped credential if the existing intake credential has unrelated access.
4. Run without arguments first. Then run with `--apply --source-key gmail:<verified-message-id>`. The first run should stage the one row or skip it if already staged. Repeat and confirm no duplicate in **Application Update Review**. Check that the Sheet status and Salesforce application stage are unchanged.
5. After the single-row test, set the job arguments to `--apply`. Schedule the separate job after Gmail update collection, using a Scheduler identity with permission to run only that job. Keep Salesforce approvals manual.

Run local tests with `python -m unittest -v` from this directory.
