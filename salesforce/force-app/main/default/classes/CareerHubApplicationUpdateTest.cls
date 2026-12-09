@IsTest
private class CareerHubApplicationUpdateTest {
    @TestSetup
    static void createReviewer() {
        PermissionSet access = [SELECT Id FROM PermissionSet WHERE Name = 'Career_Hub_Update_Reviewer' WITH SYSTEM_MODE LIMIT 1];
        User reviewer = new User(
            Alias = 'churev', Email = 'update-reviewer@example.com', EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US', LastName = 'CareerHubApplicationUpdateTest',
            LocaleSidKey = 'en_US', ProfileId = UserInfo.getProfileId(), TimeZoneSidKey = 'America/Toronto',
            Username = 'career-hub-update-' + EncodingUtil.convertToHex(Crypto.generateAesKey(128)) + '@example.com'
        );
        insert as system reviewer;
        insert as system new PermissionSetAssignment(AssigneeId = reviewer.Id, PermissionSetId = access.Id);
    }

    private static User reviewer() {
        return [SELECT Id FROM User WHERE LastName = 'CareerHubApplicationUpdateTest'
            AND Username LIKE 'career-hub-update-%@example.com' WITH SYSTEM_MODE LIMIT 1];
    }

    private static Job_Application__c application(Id employer, String key) {
        Job_Application__c row = new Job_Application__c(
            Employer__c = employer, Job_Title__c = 'CRM Consultant', Stage__c = 'Applied',
            Applied_Date__c = Date.today().addDays(-4), Source_Job_Key__c = key
        );
        insert as system row;
        return row;
    }

    private static Application_Update__c stage(String key, String stageName) {
        Application_Update__c row = new Application_Update__c(
            Employer_Name__c = 'Synthetic Employer', Job_Title__c = 'CRM Consultant',
            Source_Record_Key__c = key, Email_Date__c = Date.today().addDays(-1),
            Suggested_Stage__c = stageName, Suggested_Note__c = 'The hiring team gave no specific reason.'
        );
        insert as system row;
        return row;
    }

    @IsTest
    static void findsEmployerEvenWithoutAnApplication() {
        System.runAs(reviewer()) {
            Application_Update__c item = stage('gmail:00000000000000a3', 'Rejected');
            System.assertEquals(0, CareerHubApplicationUpdate.matchingEmployers(item.Id).size());

            Account employer = new Account(Name = 'Synthetic Employer');
            insert as system employer;
            System.assertEquals(employer.Id, CareerHubApplicationUpdate.matchingEmployers(item.Id)[0].Id);
            System.assertEquals(0, CareerHubApplicationUpdate.matches(item.Id).size());
        }
    }

    @IsTest
    static void resolvesUnknownEmployerByAccountAndDismissesWithoutChangingApplication() {
        System.runAs(reviewer()) {
            Account employer = new Account(Name = 'Shared Employer');
            insert as system employer;
            Account otherEmployer = new Account(Name = 'Different Employer');
            insert as system otherEmployer;
            Job_Application__c target = application(employer.Id, 'test:resolved-target');
            application(otherEmployer.Id, 'test:resolved-other');
            Application_Update__c item = stage('gmail:00000000000000a4', 'Rejected');
            item.Employer_Name__c = null;
            update as system item;

            Application_Update__c pending = CareerHubApplicationUpdate.queue(false)[0];
            System.assertEquals(0, CareerHubApplicationUpdate.matches(item.Id).size());
            CareerHubApplicationUpdate.resolveEmployer(item.Id, employer.Id, pending.SystemModstamp);
            List<Job_Application__c> matches = CareerHubApplicationUpdate.matches(item.Id);
            System.assertEquals(1, matches.size());
            System.assertEquals(target.Id, matches[0].Id);
            pending = CareerHubApplicationUpdate.queue(false)[0];
            System.assertEquals(null, pending.Employer_Name__c, 'Preserve the original evidence.');
            CareerHubApplicationUpdate.dismiss(item.Id, 'Duplicate notification', pending.SystemModstamp);

            System.assertEquals(0, CareerHubApplicationUpdate.queue(false).size());
            System.assertEquals(0, CareerHubApplicationUpdate.queue(true).size());
            Application_Update__c dismissed = CareerHubApplicationUpdate.dismissedHistory()[0];
            System.assertEquals('Duplicate notification', dismissed.Dismissal_Reason__c);
            System.assertEquals(UserInfo.getUserId(),
                [SELECT Dismissed_By__c FROM Application_Update__c WHERE Id = :item.Id].Dismissed_By__c);
            try {
                CareerHubApplicationUpdate.approve(item.Id, target.Id, matches[0].SystemModstamp, pending.SystemModstamp);
                System.assert(false, 'A dismissed update cannot be approved.');
            } catch (AuraHandledException expected) {
                System.assertEquals('Applied', [SELECT Stage__c FROM Job_Application__c WHERE Id = :target.Id].Stage__c);
            }
        }
    }

    @IsTest
    static void approvesOnlySelectedRequisitionAndIgnoresReplay() {
        System.runAs(reviewer()) {
            Account employer = new Account(Name = 'Synthetic Employer');
            insert as system employer;
            Job_Application__c first = application(employer.Id, 'test:update-first');
            Job_Application__c second = application(employer.Id, 'test:update-second');
            Application_Update__c item = stage('gmail:00000000000000a1', 'Rejected');
            Application_Update__c preview = CareerHubApplicationUpdate.queue(false)[0];
            Map<Id, Job_Application__c> candidates =
                new Map<Id, Job_Application__c>(CareerHubApplicationUpdate.matches(item.Id));
            System.assertEquals(2, candidates.size());
            Datetime stamp = candidates.get(second.Id).SystemModstamp;

            System.assertEquals('Update approved.',
                CareerHubApplicationUpdate.approve(item.Id, second.Id, stamp, preview.SystemModstamp));
            System.assertEquals('Already approved.',
                CareerHubApplicationUpdate.approve(item.Id, second.Id, stamp, preview.SystemModstamp));
            System.assertEquals('Applied', [SELECT Stage__c FROM Job_Application__c WHERE Id = :first.Id].Stage__c);
            System.assertEquals('Rejected', [SELECT Stage__c FROM Job_Application__c WHERE Id = :second.Id].Stage__c);
            Application_Update__c audit = CareerHubApplicationUpdate.queue(true)[0];
            System.assertEquals(second.Id, audit.Job_Application__c);
            System.assertEquals('Applied', audit.Previous_Stage__c);
            System.assertEquals('Rejected', audit.Applied_Stage__c);
            System.assertEquals(UserInfo.getUserId(), audit.Approved_By__c);
            System.assertEquals(item.Suggested_Note__c, audit.Suggested_Note__c);
            System.assertEquals(0, CareerHubApplicationUpdate.queue(false).size());
            item.Id = null;
            Database.SaveResult duplicate = Database.insert(item, false, AccessLevel.SYSTEM_MODE);
            System.assertEquals(false, duplicate.isSuccess());
            System.assertEquals(StatusCode.DUPLICATE_VALUE, duplicate.getErrors()[0].getStatusCode());
        }
    }

    @IsTest
    static void rejectsMissingOrStalePreviewWithoutSavingAndSupportsNoteOnly() {
        System.runAs(reviewer()) {
            Account employer = new Account(Name = 'Synthetic Employer');
            insert as system employer;
            Job_Application__c target = application(employer.Id, 'test:update-note');
            Application_Update__c item = stage('gmail:00000000000000a2', null);
            Datetime stamp = CareerHubApplicationUpdate.matches(item.Id)[0].SystemModstamp;
            Datetime updateStamp = CareerHubApplicationUpdate.queue(false)[0].SystemModstamp;
            try {
                CareerHubApplicationUpdate.approve(item.Id, target.Id, stamp.addSeconds(-1), updateStamp);
                System.assert(false, 'Approval requires a current preview.');
            } catch (AuraHandledException expected) {
                System.assertEquals(1, CareerHubApplicationUpdate.queue(false).size());
            }
            CareerHubApplicationUpdate.approve(item.Id, target.Id, stamp, updateStamp);
            System.assertEquals('Applied', [SELECT Stage__c FROM Job_Application__c WHERE Id = :target.Id].Stage__c);
            System.assertEquals('Applied', CareerHubApplicationUpdate.queue(true)[0].Applied_Stage__c);
        }
    }
}
