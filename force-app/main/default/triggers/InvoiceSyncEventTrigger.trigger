trigger InvoiceSyncEventTrigger on Invoice_Sync_Event__e (after insert) {
    InvoiceSyncEventHandler.handleAfterInsert(Trigger.new);
}
