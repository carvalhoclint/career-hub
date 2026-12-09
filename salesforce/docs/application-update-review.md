# Application Update Review

This Salesforce tab reviews changes to existing applications. It is separate from Application Intake, which creates new records. For this release, a Salesforce admin manually stages verified rows from the Application Updates sheet. The tab does not read or modify the sheet.

| Sheet column | Salesforce staging field |
| --- | --- |
| Employer | Employer_Name__c |
| Job Title | Job_Title__c |
| Update Type | Update_Type__c |
| Suggested Stage | Suggested_Stage__c |
| Email Date (Toronto) | Email_Date__c (YYYY-MM-DD) |
| Interview (Toronto) | Interview_Timing__c (preserve verified date, time and zone) |
| Suggested Salesforce Note | Suggested_Note__c |
| Source Record Key | Source_Record_Key__c |
| Source Email | Derived from Source Record Key; no separate import column |
| Review Status | New records are pending; do not import an approval status |

Use **Insert**, not Upsert, when staging from a CSV. The unique Gmail key rejects a replay without changing the existing row. The Gmail link uses the first signed-in account; switch Gmail accounts if needed.

1. Open **Application Update Review** from the App Launcher. Open the source email and choose **Review update**.
2. Explicitly select an existing application. Only applications under an exact Account name match are listed; title, date, application number and posting details help differentiate requisitions. If the employer uses a different name in Salesforce, an admin must verify the employer and correct the staged employer name before retrying. If you cannot distinguish two requisitions, leave the update pending.
3. Check the stage preview and click **Approve update**. A blank suggestion records the note without changing the stage. Approval links the record and preserves the proposed note, reviewer, time and before/after stages. It does not populate a rejection reason or update interview fields. View the note under **Show approved history**, or add the Application Updates related list to the Job Application page.
4. Preview again if either record changed. Approval blocks reopening closed applications, moving backwards, and applying stage changes from an earlier email date once a more recent update has been approved. Same-day emails are ordered by reviewer judgment because the sheet only supplies the email date.

Validate from the Salesforce project directory against a development org that already has the Career Hub Job Application metadata:

```sh
sf project deploy start --dry-run --target-org career-hub-dev \
  --manifest manifest/career-hub-update-review.xml \
  --test-level RunSpecifiedTests --tests CareerHubApplicationUpdateTest --wait 10
```

After validation, deploy by removing `--dry-run`, assign the `Career_Hub_Update_Reviewer` permission set, and ensure the reviewer can see the staged records and target applications. Records are private. For different admin and reviewer users, set ownership or configure sharing as needed. Add the tab to the Career Hub app navigation if desired.

For a demo, create two synthetic applications with the same employer and title but different posting URLs, and stage a rejection with no specific reason. Verify the source and select one row. Approve and check the other requisition is unchanged, the audit shows the before and after stage, and a duplicate Gmail key is rejected on insert. Also validate a blank stage as a note-only review and a changed application requiring a fresh preview. Use synthetic data and do not commit real email links or application rows.
