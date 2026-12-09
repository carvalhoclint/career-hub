@IsTest
private class CareerHubUpdateHandoffTest {
    private static final String OPERATION = 'projects/career-hub-512720/locations/us-central1/operations/test-123';

    private class CloudMock implements HttpCalloutMock {
        private String statusBody = '{"done":true,"response":{}}';
        private Integer statusCode = 200;

        public HttpResponse respond(HttpRequest request) {
            HttpResponse response = new HttpResponse();
            response.setStatusCode(statusCode);
            if (request.getMethod() == 'POST') {
                System.assertEquals('https://cloud-run.example/v2/projects/career-hub-512720/locations/us-central1/jobs/career-hub-update-handoff:run', request.getEndpoint());
                System.assertEquals('{}', request.getBody());
                response.setBody(JSON.serialize(new Map<String, Object>{ 'name' => OPERATION }));
            } else {
                System.assertEquals('https://cloud-run.example/v2/' + OPERATION, request.getEndpoint());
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
    static void startsFixedJobAndReadsOperation() {
        User operator = [SELECT Id FROM User WHERE Alias = 'chuop' AND LastName = 'Handoff Test'
            AND Username LIKE 'handoff-%@example.com' WITH SYSTEM_MODE LIMIT 1];
        System.runAs(operator) {
            CareerHubUpdateHandoff.cloudEndpoint = 'https://cloud-run.example/v2/';
            CloudMock mock = new CloudMock();
            Test.setMock(HttpCalloutMock.class, mock);
            String id = CareerHubUpdateHandoff.startHandoff();
            System.assertEquals(OPERATION, id);
            System.assertEquals('Completed', CareerHubUpdateHandoff.handoffStatus(id));
            try {
                CareerHubUpdateHandoff.handoffStatus(OPERATION + '/../other');
                System.assert(false, 'Unexpected operation paths must be rejected.');
            } catch (AuraHandledException expected) {
                System.assertEquals(2, Limits.getCallouts());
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
                System.assertEquals(5, Limits.getCallouts());
            }
        }
    }
}
