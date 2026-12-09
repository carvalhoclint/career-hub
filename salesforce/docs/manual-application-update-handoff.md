# Start a staging run from Salesforce

The operator button starts the existing Career Hub Cloud Run job using its deployed arguments. Keep the job configured for staging only (`--apply`) in the development org. Salesforce does not send job overrides, write the Sheet, or approve any application updates. The daily schedule is independent.

## Set up the connection

1. In Google Cloud, create a dedicated Salesforce caller service account. Grant it **Cloud Run Invoker** on `career-hub-update-handoff` only. To enable in-page completion status, also grant a project custom role containing only `run.operations.get`. Without that read permission the launch can still succeed; use the execution history link to check its result. Do not grant the caller the runtime identity's Sheet or Secret Manager access.
2. In Salesforce Certificate and Key Management, create a signing certificate. Register only its public X.509 certificate on the dedicated Google service account if key upload is permitted in your project. Keep the private signing key in Salesforce. If organization policy disallows this setup, use an approved credential flow instead of changing the organization policy.
3. Create a Salesforce OAuth 2.0 External Credential using the JWT Bearer Flow. Use the Google service account as the issuer, the Google token endpoint (`https://oauth2.googleapis.com/token`) as the token endpoint and JWT audience, and `https://www.googleapis.com/auth/cloud-platform` as scope. Set the signing certificate and a Named Principal; no delegated Google user is needed. Associate a Named Credential with API name `Career_Hub_Cloud_Run` and URL `https://run.googleapis.com`. Enable authorization header generation.
4. Validate this manifest against `career-hub-dev`:

   ```sh
   sf project deploy start --dry-run --target-org career-hub-dev \
     --manifest manifest/career-hub-manual-handoff.xml \
     --test-level RunSpecifiedTests --tests CareerHubUpdateHandoffTest --wait 10
   ```

5. Deploy by removing `--dry-run`, add the External Credential Principal Access to the Handoff Operator permission set in the org, and assign it to your interactive reviewer user. Keep that permission away from the Salesforce API-only stager. Check that a normal reviewer without operator access cannot see the button.
6. In Application Update Review, select **Stage updates now**. Check the Cloud Run execution history for the staging counts and check the pending queue. If Salesforce cannot confirm a request or its status, inspect execution history before retrying, because the job may already be running. With the optional setup below, the page shows four numerical counts from the matching execution's summary.

The Apex controller targets the existing Career Hub development project's job in us-central1. A different deployment needs its own target and credential.


## Show staging counts in Salesforce

1. Deploy the updated worker image to the existing Cloud Run job, preserving the job's current runtime identity, arguments, environment, and secret bindings. The updated worker emits one structured summary even when there are zero eligible rows. Roll out with one task as before.
2. Enable the Cloud Logging API and create the Salesforce Named Credential `Career_Hub_Cloud_Logging` at `https://logging.googleapis.com`, using the existing Career Hub Google External Credential and authorization header generation.
3. The Google identity used by this Named Credential needs `logging.logEntries.list` for the project. This permission can read other project logs outside this Salesforce code, so enable it only if that scope is appropriate. Otherwise use execution history; the run and its status continue to work without log access.
4. Deploy the Salesforce manifest again and run `CareerHubUpdateHandoffTest`. Trigger a run from Salesforce and compare the page counts with the exact job execution in Cloud Run. If a job stops before producing a summary, or Logging has not received it in time, the page retains the run outcome and links to execution history.
