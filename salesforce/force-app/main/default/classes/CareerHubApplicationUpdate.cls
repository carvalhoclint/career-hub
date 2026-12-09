public with sharing class CareerHubApplicationUpdate {
    private static final List<String> STAGES = new List<String>{
        'Discovered', 'Interested', 'Applied', 'Recruiter Screening', 'Interviewing', 'Offer', 'Accepted'
    };
    private static final Set<String> CLOSED = new Set<String>{'Accepted', 'Rejected', 'Withdrawn'};
    private static final Set<String> SUGGESTED = new Set<String>{
        'Recruiter Screening', 'Interviewing', 'Offer', 'Rejected'
    };

    @AuraEnabled
    public static List<Application_Update__c> queue(Boolean completed) {
        if (completed == true) {
            return [SELECT Id, Name, Employer_Name__c, Resolved_Employer__r.Name, Job_Title__c, Source_Record_Key__c,
                Update_Type__c, Suggested_Stage__c, Email_Date__c, Interview_Timing__c, Suggested_Note__c, SystemModstamp,
                Job_Application__c, Previous_Stage__c, Applied_Stage__c, Approved_At__c, Approved_By__c
                FROM Application_Update__c WHERE Approved_At__c != null WITH USER_MODE
                ORDER BY Approved_At__c DESC, Id DESC LIMIT 100];
        }
        return [SELECT Id, Name, Employer_Name__c, Resolved_Employer__r.Name, Job_Title__c, Source_Record_Key__c,
            Update_Type__c, Suggested_Stage__c, Email_Date__c, Interview_Timing__c, Suggested_Note__c, SystemModstamp
            FROM Application_Update__c WHERE Approved_At__c = null AND Dismissed_At__c = null WITH USER_MODE
            ORDER BY Email_Date__c DESC, Id DESC LIMIT 100];
    }

    @AuraEnabled
    public static List<Job_Application__c> matches(Id updateId) {
        Application_Update__c item = [
            SELECT Employer_Name__c, Resolved_Employer__c FROM Application_Update__c WHERE Id = :updateId WITH USER_MODE
        ];
        if (item.Resolved_Employer__c != null) {
            return [SELECT Id, Name, Job_Title__c, Stage__c, Applied_Date__c, Posting_URL__c,
                Source_Job_Key__c, SystemModstamp FROM Job_Application__c
                WHERE Employer__c = :item.Resolved_Employer__c WITH USER_MODE
                ORDER BY Applied_Date__c DESC NULLS LAST, Id DESC LIMIT 200];
        }
        if (String.isBlank(item.Employer_Name__c)) return new List<Job_Application__c>();
        String employer = item.Employer_Name__c.trim();
        return [SELECT Id, Name, Job_Title__c, Stage__c, Applied_Date__c, Posting_URL__c,
            Source_Job_Key__c, SystemModstamp
            FROM Job_Application__c WHERE Employer__r.Name = :employer WITH USER_MODE
            ORDER BY Applied_Date__c DESC NULLS LAST, Id DESC LIMIT 200];
    }

    @AuraEnabled
    public static List<Account> matchingEmployers(Id updateId) {
        Application_Update__c item = [
            SELECT Employer_Name__c, Resolved_Employer__c FROM Application_Update__c WHERE Id = :updateId WITH USER_MODE
        ];
        if (item.Resolved_Employer__c != null) {
            return [SELECT Id FROM Account WHERE Id = :item.Resolved_Employer__c WITH USER_MODE];
        }
        if (String.isBlank(item.Employer_Name__c)) return new List<Account>();
        String employer = item.Employer_Name__c.trim();
        return [SELECT Id FROM Account WHERE Name = :employer WITH USER_MODE LIMIT 2];
    }

    @AuraEnabled
    public static List<Application_Update__c> dismissedHistory() {
        return [SELECT Id, Name, Employer_Name__c, Resolved_Employer__r.Name, Job_Title__c,
            Source_Record_Key__c, Update_Type__c, Email_Date__c, Dismissed_At__c,
            Dismissed_By__r.Name, Dismissal_Reason__c FROM Application_Update__c
            WHERE Dismissed_At__c != null WITH USER_MODE ORDER BY Dismissed_At__c DESC, Id DESC LIMIT 100];
    }

    @AuraEnabled
    public static void resolveEmployer(Id updateId, Id accountId, Datetime expectedVersion) {
        Application_Update__c item = lockPending(updateId, expectedVersion);
        if (!String.isBlank(item.Employer_Name__c) || item.Resolved_Employer__c != null) {
            throw new AuraHandledException('This update already has an employer.');
        }
        List<Account> accounts = [SELECT Id FROM Account WHERE Id = :accountId WITH USER_MODE];
        if (accounts.isEmpty()) throw new AuraHandledException('Select an Account you can access.');
        update as system new Application_Update__c(Id = item.Id, Resolved_Employer__c = accounts[0].Id);
    }

    @AuraEnabled
    public static void dismiss(Id updateId, String reason, Datetime expectedVersion) {
        if (String.isBlank(reason) || reason.trim().length() > 255) {
            throw new AuraHandledException('Enter a dismissal reason of 1 to 255 characters.');
        }
        Application_Update__c item = lockPending(updateId, expectedVersion);
        update as system new Application_Update__c(Id = item.Id, Dismissal_Reason__c = reason.trim(),
            Dismissed_At__c = System.now(), Dismissed_By__c = UserInfo.getUserId());
    }

    private static Application_Update__c lockPending(Id updateId, Datetime expectedVersion) {
        List<Application_Update__c> items = [
            SELECT Id, Employer_Name__c, Resolved_Employer__c, Approved_At__c, Dismissed_At__c, SystemModstamp
            FROM Application_Update__c WHERE Id = :updateId WITH USER_MODE FOR UPDATE
        ];
        if (items.isEmpty() || items[0].Approved_At__c != null || items[0].Dismissed_At__c != null ||
                items[0].SystemModstamp != expectedVersion) {
            throw new AuraHandledException('This update is no longer pending or has changed. Refresh the queue.');
        }
        return items[0];
    }

    @AuraEnabled
    public static String approve(Id updateId, Id applicationId, Datetime expectedApplicationVersion,
        Datetime expectedUpdateVersion) {
        try {
            return applyUpdate(updateId, applicationId, expectedApplicationVersion, expectedUpdateVersion);
        } catch (DmlException ex) {
            throw new AuraHandledException('Could not save the review. Check permissions and validation rules, then refresh.');
        } catch (QueryException ex) {
            throw new AuraHandledException('The update or application is unavailable. Refresh the queue and check access.');
        }
    }

    private static String applyUpdate(Id updateId, Id applicationId, Datetime expectedApplicationVersion,
        Datetime expectedUpdateVersion) {
        Application_Update__c item = [
            SELECT Id, Employer_Name__c, Suggested_Stage__c, Suggested_Note__c, Email_Date__c,
                Approved_At__c, Dismissed_At__c, Resolved_Employer__c, Job_Application__c, SystemModstamp
            FROM Application_Update__c WHERE Id = :updateId WITH USER_MODE FOR UPDATE
        ];
        if (item.Dismissed_At__c != null) throw new AuraHandledException('This update was dismissed.');
        if (item.Approved_At__c != null) {
            if (item.Job_Application__c == applicationId) return 'Already approved.';
            throw new AuraHandledException('This update was already approved for another application.');
        }

        Job_Application__c target = [
            SELECT Id, Employer__c, Employer__r.Name, Stage__c, Applied_Date__c, SystemModstamp
            FROM Job_Application__c WHERE Id = :applicationId WITH USER_MODE FOR UPDATE
        ];
        Boolean matchesEmployer = item.Resolved_Employer__c != null
            ? target.Employer__c == item.Resolved_Employer__c
            : !String.isBlank(item.Employer_Name__c) && target.Employer__r != null &&
                item.Employer_Name__c.trim().equalsIgnoreCase(target.Employer__r.Name);
        if (!matchesEmployer) {
            throw new AuraHandledException('Choose an application for the employer stated in the update.');
        }
        if (target.SystemModstamp != expectedApplicationVersion ||
                item.SystemModstamp != expectedUpdateVersion) {
            throw new AuraHandledException('The update or application changed. Reopen the preview before approving.');
        }
        if (target.Applied_Date__c != null && item.Email_Date__c < target.Applied_Date__c) {
            throw new AuraHandledException('This email predates the selected application.');
        }
        String previous = target.Stage__c;
        String nextStage = String.isBlank(item.Suggested_Stage__c) ? previous : item.Suggested_Stage__c;
        if (!String.isBlank(item.Suggested_Stage__c) && !SUGGESTED.contains(nextStage)) {
            throw new AuraHandledException('The proposed stage is not supported by this review queue.');
        }
        if (nextStage != previous) {
            if (CLOSED.contains(previous) || (nextStage != 'Rejected' && STAGES.indexOf(nextStage) < STAGES.indexOf(previous))) {
                throw new AuraHandledException('Approval cannot reopen a closed application or move it to an earlier stage.');
            }
            List<Application_Update__c> newer = [
                SELECT Id FROM Application_Update__c WHERE Job_Application__c = :applicationId
                    AND Approved_At__c != null AND Email_Date__c > :item.Email_Date__c WITH USER_MODE LIMIT 1
            ];
            if (!newer.isEmpty()) {
                throw new AuraHandledException('A newer email has already been approved for this application.');
            }
            update as user new Job_Application__c(Id = target.Id, Stage__c = nextStage);
        }
        // The reviewed row was locked in user mode. Only this action can set its audit fields.
        update as system new Application_Update__c(Id = item.Id, Job_Application__c = target.Id,
            Previous_Stage__c = previous, Applied_Stage__c = nextStage,
            Approved_At__c = System.now(), Approved_By__c = UserInfo.getUserId());
        return 'Update approved.';
    }
}
