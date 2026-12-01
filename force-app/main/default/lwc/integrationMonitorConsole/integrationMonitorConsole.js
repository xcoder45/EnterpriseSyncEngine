import { LightningElement, wire } from 'lwc';
import { refreshApex } from '@salesforce/apex';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import getDashboardData from '@salesforce/apex/IntegrationMonitorController.getDashboardData';
import retryFailedSync from '@salesforce/apex/IntegrationMonitorController.retryFailedSync';

const COLUMNS = [
    { label: 'Name', fieldName: 'Name', type: 'text' },
    { label: 'Direction', fieldName: 'Direction__c', type: 'text' },
    {
        label: 'Status',
        fieldName: 'Status__c',
        type: 'text',
        cellAttributes: { class: { fieldName: 'statusClass' } }
    },
    { label: 'HTTP', fieldName: 'HTTP_Status_Code__c', type: 'number' },
    { label: 'Retries', fieldName: 'Retry_Count__c', type: 'number' },
    { label: 'Record Id', fieldName: 'Record_Id__c', type: 'text' },
    { label: 'Created', fieldName: 'CreatedDate', type: 'date' },
    {
        type: 'action',
        typeAttributes: {
            rowActions: [
                { label: 'View Payload', name: 'view' },
                { label: 'Retry Sync', name: 'retry' }
            ]
        }
    }
];

export default class IntegrationMonitorConsole extends LightningElement {
    columns = COLUMNS;
    wiredResult;
    allLogs = [];
    totalSynced = 0;
    retrying = 0;
    failed = 0;
    directionFilter = 'All';
    statusFilter = 'All';
    isModalOpen = false;
    modalPayload = '';
    modalResponse = '';
    modalError = '';

    directionOptions = [
        { label: 'All', value: 'All' },
        { label: 'Outbound', value: 'Outbound' },
        { label: 'Inbound', value: 'Inbound' }
    ];

    statusOptions = [
        { label: 'All', value: 'All' },
        { label: 'Pending', value: 'Pending' },
        { label: 'Success', value: 'Success' },
        { label: 'Failed', value: 'Failed' },
        { label: 'Retrying', value: 'Retrying' }
    ];

    @wire(getDashboardData)
    wiredDashboard(result) {
        this.wiredResult = result;
        if (result.data) {
            this.totalSynced = result.data.totalSynced || 0;
            this.retrying = result.data.retrying || 0;
            this.failed = result.data.failed || 0;
            this.allLogs = (result.data.recentLogs || []).map((row) => ({
                ...row,
                statusClass: this.statusClass(row.Status__c)
            }));
        } else if (result.error) {
            this.showToast('Error', this.reduceError(result.error), 'error');
        }
    }

    get filteredLogs() {
        return this.allLogs.filter((row) => {
            const dirOk = this.directionFilter === 'All' || row.Direction__c === this.directionFilter;
            const statusOk = this.statusFilter === 'All' || row.Status__c === this.statusFilter;
            return dirOk && statusOk;
        });
    }

    handleDirectionChange(event) {
        this.directionFilter = event.detail.value;
    }

    handleStatusChange(event) {
        this.statusFilter = event.detail.value;
    }

    handleRowAction(event) {
        const action = event.detail.action.name;
        const row = event.detail.row;
        if (action === 'view') {
            this.modalPayload = row.Payload__c || '(empty)';
            this.modalResponse = row.Response_Body__c || '(empty)';
            this.modalError = row.Error_Message__c || '';
            this.isModalOpen = true;
        } else if (action === 'retry') {
            this.handleRetry(row.Id);
        }
    }

    async handleRetry(logId) {
        try {
            await retryFailedSync({ logId });
            this.showToast('Success', 'Retry event published', 'success');
            await refreshApex(this.wiredResult);
        } catch (error) {
            this.showToast('Error', this.reduceError(error), 'error');
        }
    }

    closeModal() {
        this.isModalOpen = false;
    }

    statusClass(status) {
        if (status === 'Success') return 'slds-text-color_success';
        if (status === 'Failed') return 'slds-text-color_error';
        if (status === 'Retrying') return 'slds-text-color_warning';
        return '';
    }

    showToast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant }));
    }

    reduceError(error) {
        if (!error) return 'Unknown error';
        if (Array.isArray(error.body)) return error.body.map((e) => e.message).join(', ');
        if (error.body && typeof error.body.message === 'string') return error.body.message;
        if (typeof error.message === 'string') return error.message;
        return 'Unknown error';
    }
}
