@IsTest
private class CareerHubUpdateHandoffTest {
    private static final String OPERATION = 'projects/career-hub-512720/locations/us-central1/operations/test-123';

    private class CloudMock extends CareerHubUpdateHandoff.Transport {
        private String statusBody = '{"done":true,"response":{}}';
        private Integer statusCode = 200;
        private String logBody = '{"entries":[{"jsonPayload":{"staged":0,"alreadyStaged":2,"skipped":1,"duplicateRows":0,"private":"ignore"}}]}';

        private Integer calls = 0;

        public override HttpResponse send(HttpRequest request) {
            calls++;
            HttpResponse response = new HttpResponse();
            response.setStatusCode(statusCode);
            if (request.getEndpoint() == 'callout:Career_Hub_Cloud_Logging/v2/entries:list') {
                System.assertEquals('POST', request.getMethod());
                Map<String, Object> body = (Map<String, Object>) JSON.deserializeUntyped(request.getBody());
                String filter = (String) body.get('filter');
                System.assert(filter.contains('labels."run.googleapis.com/execution_name"="career-hub-update-handoff-123"'));
                System.assert(filter.contains('jsonPayload.event="career_hub_staging_summary"'));
                response.setBody(logBody);
            } else if (request.getMethod() == 'POST') {
                System.assertEquals('callout:Career_Hub_Cloud_Run/v2/projects/career-hub-512720/locations/us-central1/jobs/career-hub-update-handoff:run', request.getEndpoint());
                System.assertEquals('{}', request.getBody());
                response.setBody(JSON.serialize(new Map<String, Object>{ 'name' => OPERATION }));
            } else {
                System.assertEquals('callout:Career_Hub_Cloud_Run/v2/' + OPERATION, request.getEndpoint());
                response.setBody(statusBody);
            }
            return response;
        }
    }

    @TestSetup
    static void createOperator() {
        PermissionSet access = [SELECT Id FROM PermissionSet
            WHERE Name = 'Career_Hub_Handoff_Operator' WITH SYSTEM_MODE LIMIT 1];
        User operator = new User(Alias = 'chuop', Email = 'operator@example.com',
            EmailEncodingKey = 'UTF-8', LanguageLocaleKey = 'en_US', LastName = 'Handoff Test',
            LocaleSidKey = 'en_US', ProfileId = UserInfo.getProfileId(), TimeZoneSidKey = 'America/Toronto',
            Username = 'handoff-' + EncodingUtil.convertToHex(Crypto.generateAesKey(128)) + '@example.com');
        insert as system operator;
        insert as system new PermissionSetAssignment(AssigneeId = operator.Id, PermissionSetId = access.Id);
    }

    @IsTest
    static void readsOnlyCountsForTheMatchingExecution() {
        User operator = [SELECT Id FROM User WHERE Alias = 'chuop' AND LastName = 'Handoff Test'
            AND Username LIKE 'handoff-%@example.com' WITH SYSTEM_MODE LIMIT 1];
        System.runAs(operator) {
            CloudMock mock = new CloudMock();
            CareerHubUpdateHandoff.transport = mock;
            mock.statusBody = '{"done":true,"response":{"name":'
                + '"projects/career-hub-512720/locations/us-central1/jobs/other/executions/other-123"}}';
            System.assertEquals(null, CareerHubUpdateHandoff.handoffCounts(OPERATION));
            System.assertEquals(1, mock.calls, 'Never look up logs for a different job.');

            mock.statusBody = '{"done":true,"response":{"name":'
                + '"projects/career-hub-512720/locations/us-central1/jobs/career-hub-update-handoff/executions/career-hub-update-handoff-123"}}';
            Map<String, Object> counts = CareerHubUpdateHandoff.handoffCounts(OPERATION);
            System.assertEquals(4, counts.size(), 'Return only the counters.');
            System.assertEquals(0, counts.get('staged'));
            System.assertEquals(2, counts.get('alreadyStaged'));
            System.assertEquals(1, counts.get('skipped'));

            mock.logBody = '{}';
            System.assertEquals(null, CareerHubUpdateHandoff.handoffCounts(OPERATION));
        }
    }

    @IsTest
    static void startsFixedJobAndReadsOperation() {
        User operator = [SELECT Id FROM User WHERE Alias = 'chuop' AND LastName = 'Handoff Test'
            AND Username LIKE 'handoff-%@example.com' WITH SYSTEM_MODE LIMIT 1];
        System.runAs(operator) {
            CloudMock mock = new CloudMock();
            CareerHubUpdateHandoff.transport = mock;
            String id = CareerHubUpdateHandoff.startHandoff();
            System.assertEquals(OPERATION, id);
            System.assertEquals('Completed', CareerHubUpdateHandoff.handoffStatus(id));
            try {
                CareerHubUpdateHandoff.handoffStatus(OPERATION + '/../other');
                System.assert(false, 'Unexpected operation paths must be rejected.');
            } catch (AuraHandledException expected) {
                System.assertEquals(2, mock.calls);
            }
            mock.statusBody = '{}';
            System.assertEquals('Running', CareerHubUpdateHandoff.handoffStatus(id));
            mock.statusBody = '{"done":true,"error":{"code":13}}';
            System.assertEquals('Failed', CareerHubUpdateHandoff.handoffStatus(id));
            mock.statusCode = 403;
            try {
                CareerHubUpdateHandoff.handoffStatus(id);
                System.assert(false, 'Access failures must not look like success.');
            } catch (AuraHandledException expected) {
                System.assertEquals(5, mock.calls);
            }
        }
    }
}
