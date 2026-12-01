# Event-Driven ERP & Payment Gateway Synchronization Engine

This project implements an event-driven Salesforce integration engine in SFDX source format. It synchronizes closed-won Opportunities to an external ERP/Payment Gateway, handles retries with exponential backoff, processes secure inbound payment webhooks, and provides an LWC admin console for monitoring and manual retry.

## Architecture

```mermaid
sequenceDiagram
    autonumber
    participant User
    participant Opp as Opportunity (Salesforce)
    participant Trg as OpportunityTrigger/Handler
    participant EVT as Invoice_Sync_Event__e (Platform Event)
    participant ETrg as InvoiceSyncEventTrigger/Handler
    participant Q as ERPInvoiceCalloutQueueable
    participant ERP as ERP Payment Gateway
    participant Log as Integration_Log__c
    participant WH as PaymentWebhookService (REST)
    participant LWC as integrationMonitorConsole

    User->>Opp: Update StageName to "Closed Won" (Amount > 0)
    Opp->>Trg: after update
    Trg->>EVT: Publish Invoice_Sync_Event__e
    Trg->>Opp: Set Payment_Sync_Status__c = "Queued"

    EVT->>ETrg: after insert (async)
    ETrg->>Q: System.enqueueJob(..., chunked max 50)
    Q->>ERP: POST callout:ERP_Payment_Gateway/v1/invoices

    alt 200/201 Success
        ERP-->>Q: invoiceId
        Q->>Opp: Set ERP_Invoice_Id__c, Payment_Sync_Status__c="Invoiced" (USER_MODE/stripInaccessible)
        Q->>Log: Create Outbound Success log
    else 5xx / CalloutException and Retry < 3
        ERP-->>Q: 5xx / exception
        Q->>Log: Create Outbound Retrying log
        Q->>Q: Re-enqueue with delay Math.pow(2, retryAttempt) minutes
    else Terminal failure (Retry >= 3 or non-retryable)
        ERP-->>Q: error / non-retryable
        Q->>Opp: Set Payment_Sync_Status__c="Sync Failed"
        Q->>Log: Create Outbound Failed log
    end

    ERP->>WH: POST /services/apexrest/webhooks/payment/v1 (X-Webhook-Signature)
    WH->>WH: Validate HMAC-SHA256 against Integration_Config__mdt secret
    alt Invalid/Missing signature
        WH-->>ERP: 401 + Inbound Failed log
    else Invoice not found
        WH-->>ERP: 404 + Inbound Failed log
    else Valid + succeeded
        WH->>Opp: FOR UPDATE by ERP_Invoice_Id__c, set Payment_Sync_Status__c="Paid"
        WH->>Log: Create Inbound Success log
        WH-->>ERP: 200 OK
    end

    LWC->>Log: Query KPIs + latest 50 logs
    User->>LWC: Click "Retry Sync"
    LWC->>EVT: Controller republishes Invoice_Sync_Event__e
```

## Data Model & Metadata

### Custom Object: `Integration_Log__c`
- `Direction__c` (Picklist): Outbound, Inbound
- `Status__c` (Picklist): Pending, Success, Failed, Retrying
- `Payload__c` (Long Text Area 32768)
- `Response_Body__c` (Long Text Area 32768)
- `HTTP_Status_Code__c` (Number 3,0)
- `Retry_Count__c` (Number 2,0, default 0)
- `Record_Id__c` (Text 18, External ID)
- `Error_Message__c` (Text 255)

### Opportunity Custom Fields
- `ERP_Invoice_Id__c` (Text 50, External ID, Unique)
- `Payment_Sync_Status__c` (Picklist): Not Started, Queued, Invoiced, Paid, Sync Failed

### Platform Event: `Invoice_Sync_Event__e` (High Volume)
- `Opportunity_Id__c` (Text 18)
- `Account_Name__c` (Text 255)
- `Amount__c` (Number 16,2)
- `Retry_Attempt__c` (Number 2,0)

### Custom Metadata Type: `Integration_Config__mdt`
- `Webhook_Secret__c` (Text 255)
- Default record: `Integration_Config.Default_Gateway` with sample secret (`sample-webhook-secret-change-me`) - replace in target orgs.

### Security
- Permission Set: `Integration_Engine_Admin`
  - Full CRUD + FLS for `Integration_Log__c`
  - FLS for Opportunity custom fields
  - Create/Read access for `Invoice_Sync_Event__e`
- Assigned to default org user during Phase 1 verification.

## Key Components

- `OpportunityTrigger` / `OpportunityTriggerHandler`: bulkified, recursion-safe; publishes sync events and queues Opportunities on Closed Won transition with Amount > 0.
- `InvoiceSyncEventTrigger` / `InvoiceSyncEventHandler`: chunks events (max 50) and enqueues callouts.
- `ERPInvoiceCalloutQueueable`: POSTs to `callout:ERP_Payment_Gateway/v1/invoices`, handles 200/201, 5xx/callout retries with exponential delay, terminal failure logging/state updates.
- `PaymentWebhookService` (`@RestResource` `/webhooks/payment/v1/*`): validates `X-Webhook-Signature` HMAC-SHA256, locks Opportunity by `ERP_Invoice_Id__c`, updates Paid on `succeeded`, logs inbound result, returns 200/401/404.
- `IntegrationMonitorController` + `integrationMonitorConsole` LWC: KPI cards (Total Synced, Retrying, Failed), latest 50 logs, Direction/Status filters, View Payload modal, Retry Sync action with `refreshApex`.

## Setup & Deployment

### Prerequisites
- Salesforce CLI (`sf`) or `npx @salesforce/cli`
- Authenticated default org (or pass `--target-org`)

### Named Credential
Create/configure a Named Credential named `ERP_Payment_Gateway` pointing to your ERP endpoint. The project includes a placeholder metadata deployment; update endpoint/auth for your environment.

### Deploy
```bash
npx @salesforce/cli project deploy start --source-dir force-app --target-org <alias>
npx @salesforce/cli org assign permset --name Integration_Engine_Admin --target-org <alias>
```

### Run Tests
```bash
npx @salesforce/cli apex run test --class-names ERPIntegrationTest --result-format human --code-coverage --wait 20 --target-org <alias>
```

## CI/CD

GitHub Actions workflow: `.github/workflows/ci.yml`
- Triggers on PR/push to main/master.
- Installs Node + Salesforce CLI.
- Authenticates using `SFDX_AUTH_URL` repository secret.
- Runs dry-run deploy validation.
- Runs `ERPIntegrationTest` with code coverage.

Required secret:
- `SFDX_AUTH_URL`: `sf org display --verbose --json` auth URL value for CI org.

## Notes

- The queueable uses `System.enqueueJob(job, delayMinutes)` for exponential retry delay (`Math.pow(2, retryAttempt)` minutes). Verify delay behavior in your target org's API/runtime constraints.
- Webhook secret is stored in Custom Metadata for this implementation; for production, consider protected metadata / secret management patterns appropriate to your security model.
- Tests use `HttpCalloutMock`, `Test.startTest/stopTest`, and platform-event delivery to cover outbound/inbound flows and error paths.
