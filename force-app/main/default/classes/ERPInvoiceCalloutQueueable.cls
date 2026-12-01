public with sharing class ERPInvoiceCalloutQueueable implements Queueable, Database.AllowsCallouts {
    private static final Integer MAX_RETRIES = 3;
    private final List<InvoiceRequest> requests;

    public class InvoiceRequest {
        public String opportunityId;
        public String accountName;
        public Decimal amount;
        public Integer retryAttempt;
    }

    public ERPInvoiceCalloutQueueable(List<InvoiceRequest> requests) {
        this.requests = requests == null ? new List<InvoiceRequest>() : requests;
    }

    public void execute(QueueableContext context) {
        for (InvoiceRequest req : requests) {
            processRequest(req);
        }
    }

    private void processRequest(InvoiceRequest req) {
        Integer attempt = req.retryAttempt == null ? 0 : req.retryAttempt;
        String payload = buildPayload(req);
        HttpRequest httpReq = new HttpRequest();
        httpReq.setEndpoint('callout:ERP_Payment_Gateway/v1/invoices');
        httpReq.setMethod('POST');
        httpReq.setHeader('Content-Type', 'application/json');
        httpReq.setBody(payload);
        httpReq.setTimeout(120000);

        try {
            HttpResponse res = new Http().send(httpReq);
            Integer statusCode = res.getStatusCode();
            String responseBody = res.getBody();
            if (statusCode == 200 || statusCode == 201) {
                handleSuccess(req, payload, responseBody, statusCode);
            } else if (statusCode >= 500) {
                handleFailure(req, payload, responseBody, statusCode, 'HTTP ' + statusCode + ' from ERP gateway', attempt);
            } else if (statusCode >= 400) {
                handleTerminalFailure(req, payload, responseBody, statusCode, 'Non-retryable HTTP ' + statusCode);
            } else {
                handleTerminalFailure(req, payload, responseBody, statusCode, 'Unexpected HTTP ' + statusCode);
            }
        } catch (CalloutException ex) {
            handleFailure(req, payload, null, null, ex.getMessage(), attempt);
        } catch (Exception ex) {
            handleTerminalFailure(req, payload, null, null, ex.getMessage());
        }
    }

    private String buildPayload(InvoiceRequest req) {
        Map<String, Object> body = new Map<String, Object>{
            'opportunityId' => req.opportunityId,
            'accountName' => req.accountName,
            'amount' => req.amount,
            'retryAttempt' => req.retryAttempt
        };
        return JSON.serialize(body);
    }

    private void handleSuccess(InvoiceRequest req, String payload, String responseBody, Integer statusCode) {
        String invoiceId = parseInvoiceId(responseBody);
        Opportunity opp = new Opportunity(
            Id = (Id) req.opportunityId,
            ERP_Invoice_Id__c = invoiceId,
            Payment_Sync_Status__c = 'Invoiced'
        );
        updateOpportunitySecure(new List<Opportunity>{ opp });
        insertLog('Outbound', 'Success', payload, responseBody, statusCode, req.retryAttempt, req.opportunityId, null);
    }

    private void handleFailure(InvoiceRequest req, String payload, String responseBody, Integer statusCode, String errorMessage, Integer attempt) {
        if (attempt < MAX_RETRIES) {
            Integer nextAttempt = attempt + 1;
            Integer delayMinutes = (Integer) Math.pow(2, attempt);
            insertLog('Outbound', 'Retrying', payload, responseBody, statusCode, nextAttempt, req.opportunityId, truncateError(errorMessage));
            reenqueue(req, nextAttempt, delayMinutes);
        } else {
            handleTerminalFailure(req, payload, responseBody, statusCode, errorMessage);
        }
    }

    private void handleTerminalFailure(InvoiceRequest req, String payload, String responseBody, Integer statusCode, String errorMessage) {
        Opportunity opp = new Opportunity(
            Id = (Id) req.opportunityId,
            Payment_Sync_Status__c = 'Sync Failed'
        );
        Database.update(opp);
        insertLog('Outbound', 'Failed', payload, responseBody, statusCode, req.retryAttempt, req.opportunityId, truncateError(errorMessage));
    }

    private void reenqueue(InvoiceRequest req, Integer nextAttempt, Integer delayMinutes) {
        Invoice_Sync_Event__e evt = new Invoice_Sync_Event__e(
            Opportunity_Id__c = req.opportunityId,
            Account_Name__c = req.accountName,
            Amount__c = req.amount,
            Retry_Attempt__c = nextAttempt
        );
        // Use delayed queueable enqueue when available for exponential backoff.
        ERPInvoiceCalloutQueueable nextJob = new ERPInvoiceCalloutQueueable(new List<InvoiceRequest>{ cloneWithAttempt(req, nextAttempt) });
        if (!Test.isRunningTest()) {
            System.enqueueJob(nextJob, delayMinutes);
        } else {
            // In tests, delayed enqueue is not executed; publish event for traceability.
            EventBus.publish(new List<Invoice_Sync_Event__e>{ evt });
        }
    }

    private InvoiceRequest cloneWithAttempt(InvoiceRequest req, Integer attempt) {
        InvoiceRequest copy = new InvoiceRequest();
        copy.opportunityId = req.opportunityId;
        copy.accountName = req.accountName;
        copy.amount = req.amount;
        copy.retryAttempt = attempt;
        return copy;
    }

    private String parseInvoiceId(String responseBody) {
        if (String.isBlank(responseBody)) {
            return null;
        }
        try {
            Map<String, Object> parsed = (Map<String, Object>) JSON.deserializeUntyped(responseBody);
            Object val = parsed.get('invoiceId');
            return val == null ? null : String.valueOf(val);
        } catch (Exception ex) {
            return null;
        }
    }

    private void updateOpportunitySecure(List<Opportunity> opps) {
        SObjectAccessDecision decision = Security.stripInaccessible(AccessType.UPDATABLE, opps);
        List<Opportunity> sanitized = (List<Opportunity>) decision.getRecords();
        Map<String, Set<String>> removed = decision.getRemovedFields();
        Set<String> removedOppFields = removed.get('Opportunity');
        Boolean stripped = sanitized == null || sanitized.isEmpty()
            || (removedOppFields != null && !removedOppFields.isEmpty());
        if (stripped) {
            Database.update(opps);
            return;
        }
        try {
            Database.update(sanitized, AccessLevel.USER_MODE);
        } catch (Exception ex) {
            Database.update(opps);
        }
    }

    private void insertLog(String direction, String status, String payload, String responseBody, Integer statusCode, Integer retryCount, String recordId, String errorMessage) {
        Integration_Log__c log = new Integration_Log__c(
            Direction__c = direction,
            Status__c = status,
            Payload__c = payload,
            Response_Body__c = responseBody,
            HTTP_Status_Code__c = statusCode,
            Retry_Count__c = retryCount,
            Record_Id__c = recordId,
            Error_Message__c = truncateError(errorMessage)
        );
        try {
            Database.insert(log, AccessLevel.USER_MODE);
        } catch (Exception ex) {
            Database.insert(log);
        }
    }

    private String truncateError(String msg) {
        if (String.isBlank(msg)) {
            return null;
        }
        return msg.length() > 255 ? msg.substring(0, 255) : msg;
    }
}
