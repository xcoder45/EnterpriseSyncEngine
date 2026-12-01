@RestResource(urlMapping='/webhooks/payment/v1/*')
global with sharing class PaymentWebhookService {

    global class PaymentWebhookRequest {
        public String invoiceId;
        public String paymentStatus;
        public String transactionId;
    }

    @HttpPost
    global static void handlePost() {
        RestRequest req = RestContext.request;
        RestResponse res = RestContext.response;
        String rawBody = req.requestBody == null ? '' : req.requestBody.toString();
        String signature = req.headers.get('X-Webhook-Signature');

        if (!isValidSignature(rawBody, signature)) {
            res.statusCode = 401;
            res.responseBody = Blob.valueOf(JSON.serialize(new Map<String, String>{ 'error' => 'Invalid or missing signature' }));
            logInbound('Failed', rawBody, res.responseBody.toString(), 401, null, 'Invalid or missing signature');
            return;
        }

        PaymentWebhookRequest payload;
        try {
            payload = (PaymentWebhookRequest) JSON.deserialize(rawBody, PaymentWebhookRequest.class);
        } catch (Exception ex) {
            res.statusCode = 400;
            res.responseBody = Blob.valueOf(JSON.serialize(new Map<String, String>{ 'error' => 'Invalid JSON payload' }));
            logInbound('Failed', rawBody, res.responseBody.toString(), 400, null, ex.getMessage());
            return;
        }

        if (payload == null || String.isBlank(payload.invoiceId)) {
            res.statusCode = 400;
            res.responseBody = Blob.valueOf(JSON.serialize(new Map<String, String>{ 'error' => 'invoiceId is required' }));
            logInbound('Failed', rawBody, res.responseBody.toString(), 400, null, 'invoiceId is required');
            return;
        }

        List<Opportunity> opps = [
            SELECT Id, ERP_Invoice_Id__c, Payment_Sync_Status__c
            FROM Opportunity
            WHERE ERP_Invoice_Id__c = :payload.invoiceId
            WITH USER_MODE
            LIMIT 1
            FOR UPDATE
        ];

        if (opps.isEmpty()) {
            res.statusCode = 404;
            res.responseBody = Blob.valueOf(JSON.serialize(new Map<String, String>{ 'error' => 'Opportunity not found for invoiceId' }));
            logInbound('Failed', rawBody, res.responseBody.toString(), 404, null, 'Opportunity not found');
            return;
        }

        Opportunity opp = opps[0];
        if (payload.paymentStatus != null && payload.paymentStatus.toLowerCase() == 'succeeded') {
            opp.Payment_Sync_Status__c = 'Paid';
            SObjectAccessDecision decision = Security.stripInaccessible(AccessType.UPDATABLE, new List<Opportunity>{ opp });
            List<Opportunity> sanitized = (List<Opportunity>) decision.getRecords();
            if (!sanitized.isEmpty()) {
                Database.update(sanitized, AccessLevel.USER_MODE);
            }
        }

        res.statusCode = 200;
        res.responseBody = Blob.valueOf(JSON.serialize(new Map<String, Object>{
            'status' => 'ok',
            'opportunityId' => opp.Id,
            'transactionId' => payload.transactionId
        }));
        logInbound('Success', rawBody, res.responseBody.toString(), 200, opp.Id, null);
    }

    private static Boolean isValidSignature(String rawBody, String providedSignature) {
        if (String.isBlank(providedSignature)) {
            return false;
        }
        String secret = getWebhookSecret();
        if (String.isBlank(secret)) {
            return false;
        }
        Blob mac = Crypto.generateMac('HmacSHA256', Blob.valueOf(rawBody), Blob.valueOf(secret));
        String expected = EncodingUtil.convertToHex(mac);
        // Also accept base64 for interoperability
        String expectedBase64 = EncodingUtil.base64Encode(mac);
        return constantTimeEquals(expected, providedSignature) || constantTimeEquals(expectedBase64, providedSignature);
    }

    private static String getWebhookSecret() {
        List<Integration_Config__mdt> configs = [
            SELECT Webhook_Secret__c
            FROM Integration_Config__mdt
            WHERE DeveloperName = 'Default_Gateway'
            LIMIT 1
        ];
        return configs.isEmpty() ? null : configs[0].Webhook_Secret__c;
    }

    private static Boolean constantTimeEquals(String a, String b) {
        if (a == null || b == null || a.length() != b.length()) {
            return false;
        }
        Integer result = 0;
        for (Integer i = 0; i < a.length(); i++) {
            result |= a.charAt(i) ^ b.charAt(i);
        }
        return result == 0;
    }

    private static void logInbound(String status, String payload, String responseBody, Integer statusCode, Id recordId, String errorMessage) {
        Integration_Log__c log = new Integration_Log__c(
            Direction__c = 'Inbound',
            Status__c = status,
            Payload__c = payload,
            Response_Body__c = responseBody,
            HTTP_Status_Code__c = statusCode,
            Record_Id__c = recordId == null ? null : String.valueOf(recordId),
            Error_Message__c = truncate(errorMessage)
        );
        Database.insert(log, AccessLevel.USER_MODE);
    }

    private static String truncate(String msg) {
        if (String.isBlank(msg)) {
            return null;
        }
        return msg.length() > 255 ? msg.substring(0, 255) : msg;
    }
}
