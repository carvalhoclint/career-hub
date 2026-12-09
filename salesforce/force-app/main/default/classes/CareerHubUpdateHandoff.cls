public with sharing class CareerHubUpdateHandoff {
    private static final String CLOUD = 'callout:Career_Hub_Cloud_Run/v2/';
    private static final String LOCATION = 'projects/career-hub-512720/locations/us-central1/';
    private static final String JOB = 'jobs/career-hub-update-handoff';

    public virtual class Transport {
        public virtual HttpResponse send(HttpRequest request) {
            return new Http().send(request);
        }
    }

    @TestVisible private static Transport transport = new Transport();

    @AuraEnabled
    public static String startHandoff() {
        requireOperator();
        Map<String, Object> result = callCloud('POST', LOCATION + JOB + ':run');
        String operation = (String) result.get('name');
        if (!validOperation(operation)) {
            throw new AuraHandledException('Google Cloud did not return a usable operation. Check execution history before retrying.');
        }
        return operation;
    }

    @AuraEnabled
    public static String handoffStatus(String operation) {
        requireOperator();
        if (!validOperation(operation)) {
            throw new AuraHandledException('Invalid handoff operation.');
        }
        Map<String, Object> result = callCloud('GET', operation);
        if ((Boolean) result.get('done') != true) return 'Running';
        if (result.get('error') != null) return 'Failed';
        return 'Completed';
    }

    private static Boolean validOperation(String operation) {
        return operation != null && operation.startsWith(LOCATION + 'operations/') &&
            Pattern.matches('[A-Za-z0-9_-]{1,128}', operation.substring((LOCATION + 'operations/').length()));
    }

    private static void requireOperator() {
        if (!FeatureManagement.checkPermission('Career_Hub_Start_Update_Handoff')) {
            throw new AuraHandledException('You do not have permission to run the handoff.');
        }
    }

    private static Map<String, Object> callCloud(String method, String resource) {
        HttpRequest request = new HttpRequest();
        request.setEndpoint(CLOUD + resource);
        request.setMethod(method);
        request.setTimeout(15000);
        if (method == 'POST') {
            request.setHeader('Content-Type', 'application/json');
            request.setBody('{}');
        }
        HttpResponse response;
        try {
            response = transport.send(request);
        } catch (CalloutException ex) {
            throw new AuraHandledException('Could not confirm the handoff request. Check Cloud Run execution history before retrying.');
        }
        Integer code = response.getStatusCode();
        if (code < 200 || code >= 300) {
            throw new AuraHandledException('Google Cloud returned HTTP ' + code + '. Check credential access and Cloud Run execution history.');
        }
        try {
            return (Map<String, Object>) JSON.deserializeUntyped(response.getBody());
        } catch (Exception ex) {
            throw new AuraHandledException('Google Cloud returned an unexpected response. Check Cloud Run execution history.');
        }
    }
}
