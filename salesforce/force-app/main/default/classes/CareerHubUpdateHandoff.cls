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

    @AuraEnabled
    public static Map<String, Object> handoffCounts(String operation) {
        requireOperator();
        if (!validOperation(operation)) throw new AuraHandledException('Invalid handoff operation.');
        Map<String, Object> run = callCloud('GET', operation);
        if ((Boolean) run.get('done') != true) return null;
        Map<String, Object> execution = (Map<String, Object>) run.get('response');
        if (execution == null) execution = (Map<String, Object>) run.get('metadata');
        if (execution == null) return null;

        String name = (String) execution.get('name');
        String prefix = LOCATION + JOB + '/executions/';
        if (name == null || !name.startsWith(prefix)) return null;
        String executionId = name.substring(prefix.length());
        if (!Pattern.matches('[a-z0-9-]{1,63}', executionId)) return null;

        String filter = 'resource.type="cloud_run_job"'
            + ' AND resource.labels.project_id="career-hub-512720"'
            + ' AND resource.labels.location="us-central1"'
            + ' AND resource.labels.job_name="career-hub-update-handoff"'
            + ' AND (labels.execution_name="' + executionId + '" OR labels."run.googleapis.com/execution_name"="' + executionId + '")'
            + ' AND jsonPayload.event="career_hub_staging_summary"';

        HttpRequest request = new HttpRequest();
        request.setEndpoint('callout:Career_Hub_Cloud_Logging/v2/entries:list');
        request.setMethod('POST');
        request.setHeader('Content-Type', 'application/json');
        request.setTimeout(15000);
        request.setBody(JSON.serialize(new Map<String, Object>{
            'resourceNames' => new List<String>{'projects/career-hub-512720'},
            'filter' => filter, 'orderBy' => 'timestamp desc', 'pageSize' => 1
        }));
        HttpResponse response = transport.send(request);
        if (response.getStatusCode() != 200) {
            throw new AuraHandledException('Staging counts are unavailable. Check Cloud Run history.');
        }
        Map<String, Object> page = (Map<String, Object>) JSON.deserializeUntyped(response.getBody());
        List<Object> entries = (List<Object>) page.get('entries');
        if (entries == null || entries.isEmpty()) return null;
        Map<String, Object> entry = (Map<String, Object>) entries[0];
        Map<String, Object> payload = (Map<String, Object>) entry.get('jsonPayload');
        if (payload == null) return null;
        Map<String, Object> counts = new Map<String, Object>();
        for (String key : new List<String>{'staged', 'alreadyStaged', 'skipped', 'duplicateRows'}) {
            Object count = payload.get(key);
            if (!(count instanceof Integer) || (Integer) count < 0) return null;
            counts.put(key, count);
        }
        return counts;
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
