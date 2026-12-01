public with sharing class IntegrationMonitorController {
    public class DashboardData {
        @AuraEnabled public Integer totalSynced;
        @AuraEnabled public Integer retrying;
        @AuraEnabled public Integer failed;
        @AuraEnabled public List<Integration_Log__c> recentLogs;
    }

    @AuraEnabled(cacheable=true)
    public static DashboardData getDashboardData() {
        DashboardData data = new DashboardData();
        data.totalSynced = [SELECT COUNT() FROM Integration_Log__c WHERE Status__c = 'Success' WITH USER_MODE];
        data.retrying = [SELECT COUNT() FROM Integration_Log__c WHERE Status__c = 'Retrying' WITH USER_MODE];
        data.failed = [SELECT COUNT() FROM Integration_Log__c WHERE Status__c = 'Failed' WITH USER_MODE];
        data.recentLogs = [
            SELECT Id, Name, Direction__c, Status__c, Payload__c, Response_Body__c,
                   HTTP_Status_Code__c, Retry_Count__c, Record_Id__c, Error_Message__c, CreatedDate
            FROM Integration_Log__c
            WITH USER_MODE
            ORDER BY CreatedDate DESC
            LIMIT 50
        ];
        return data;
    }

    @AuraEnabled
    public static Id retryFailedSync(Id logId) {
        if (logId == null) {
            throw new AuraHandledException('logId is required');
        }
        Integration_Log__c logRec = [
            SELECT Id, Record_Id__c, Payload__c, Direction__c, Status__c
            FROM Integration_Log__c
            WHERE Id = :logId
            WITH USER_MODE
            LIMIT 1
        ];
        if (logRec.Direction__c != 'Outbound') {
            throw new AuraHandledException('Only outbound logs can be retried');
        }
        if (String.isBlank(logRec.Record_Id__c)) {
            throw new AuraHandledException('Log has no associated Record Id');
        }

        Opportunity opp;
        try {
            opp = [
                SELECT Id, Name, Account.Name, Amount
                FROM Opportunity
                WHERE Id = :logRec.Record_Id__c
                WITH USER_MODE
                LIMIT 1
            ];
        } catch (Exception ex) {
            throw new AuraHandledException('Unable to find Opportunity: ' + ex.getMessage());
        }

        Invoice_Sync_Event__e evt = new Invoice_Sync_Event__e(
            Opportunity_Id__c = String.valueOf(opp.Id),
            Account_Name__c = opp.Account != null ? opp.Account.Name : opp.Name,
            Amount__c = opp.Amount,
            Retry_Attempt__c = 0
        );
        Database.SaveResult sr = EventBus.publish(evt);
        if (!sr.isSuccess()) {
            throw new AuraHandledException('Failed to publish retry event: ' + sr.getErrors()[0].getMessage());
        }
        return logRec.Id;
    }
}
