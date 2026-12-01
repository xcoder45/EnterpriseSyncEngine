public with sharing class OpportunityTriggerHandler {
    private static Set<Id> processedOpportunityIds = new Set<Id>();

    public static void handleAfterUpdate(List<Opportunity> newList, Map<Id, Opportunity> oldMap) {
        List<Opportunity> toQueue = new List<Opportunity>();
        List<Invoice_Sync_Event__e> events = new List<Invoice_Sync_Event__e>();

        for (Opportunity opp : newList) {
            Opportunity oldOpp = oldMap.get(opp.Id);
            if (oldOpp == null) {
                continue;
            }
            Boolean transitionedToClosedWon = opp.StageName == 'Closed Won' && oldOpp.StageName != 'Closed Won';
            Boolean qualifies = transitionedToClosedWon && opp.Amount != null && opp.Amount > 0;
            if (!qualifies || processedOpportunityIds.contains(opp.Id)) {
                continue;
            }
            processedOpportunityIds.add(opp.Id);
            toQueue.add(new Opportunity(
                Id = opp.Id,
                Payment_Sync_Status__c = 'Queued'
            ));
            events.add(new Invoice_Sync_Event__e(
                Opportunity_Id__c = String.valueOf(opp.Id),
                Account_Name__c = opp.AccountId != null ? String.valueOf(opp.AccountId) : null,
                Amount__c = opp.Amount,
                Retry_Attempt__c = 0
            ));
        }

        if (toQueue.isEmpty()) {
            return;
        }

        List<Database.SaveResult> eventResults = EventBus.publish(events);
        for (Integer i = 0; i < eventResults.size(); i++) {
            if (!eventResults[i].isSuccess()) {
                Database.Error err = eventResults[i].getErrors()[0];
                System.debug(LoggingLevel.ERROR, 'Failed to publish Invoice_Sync_Event__e for Opportunity ' + toQueue[i].Id + ': ' + err.getMessage());
            }
        }

        updateOppStatus(toQueue);
    }

    private static void updateOppStatus(List<Opportunity> oppsToUpdate) {
        List<Opportunity> accessible = Security.stripInaccessible(
            AccessType.UPDATABLE,
            oppsToUpdate
        ).getRecords();
        if (!accessible.isEmpty()) {
            Database.update(accessible, AccessLevel.USER_MODE);
        }
    }

    @TestVisible
    private static void resetProcessed() {
        processedOpportunityIds.clear();
    }
}
