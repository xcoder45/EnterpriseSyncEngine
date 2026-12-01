public with sharing class InvoiceSyncEventHandler {
    private static final Integer MAX_CALLOUTS_PER_TRANSACTION = 50;

    public static void handleAfterInsert(List<Invoice_Sync_Event__e> events) {
        List<Invoice_Sync_Event__e> batch = new List<Invoice_Sync_Event__e>();
        for (Invoice_Sync_Event__e evt : events) {
            batch.add(evt);
            if (batch.size() == MAX_CALLOUTS_PER_TRANSACTION) {
                enqueueBatch(batch);
                batch = new List<Invoice_Sync_Event__e>();
            }
        }
        if (!batch.isEmpty()) {
            enqueueBatch(batch);
        }
    }

    private static void enqueueBatch(List<Invoice_Sync_Event__e> batch) {
        List<ERPInvoiceCalloutQueueable.InvoiceRequest> requests = new List<ERPInvoiceCalloutQueueable.InvoiceRequest>();
        for (Invoice_Sync_Event__e evt : batch) {
            ERPInvoiceCalloutQueueable.InvoiceRequest req = new ERPInvoiceCalloutQueueable.InvoiceRequest();
            req.opportunityId = evt.Opportunity_Id__c;
            req.accountName = evt.Account_Name__c;
            req.amount = evt.Amount__c;
            req.retryAttempt = evt.Retry_Attempt__c == null ? 0 : Integer.valueOf(evt.Retry_Attempt__c);
            requests.add(req);
        }
        System.enqueueJob(new ERPInvoiceCalloutQueueable(requests));
    }
}
