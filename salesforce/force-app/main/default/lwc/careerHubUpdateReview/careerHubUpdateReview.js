import { LightningElement } from 'lwc';
import queue from '@salesforce/apex/CareerHubApplicationUpdate.queue';
import matches from '@salesforce/apex/CareerHubApplicationUpdate.matches';
import approve from '@salesforce/apex/CareerHubApplicationUpdate.approve';

export default class CareerHubUpdateReview extends LightningElement {
    rows = [];
    candidates = [];
    item;
    target;
    completed = false;
    busy = false;
    error;
    notice;

    connectedCallback() {
        this.refresh();
    }

    get empty() {
        return !this.rows.length && !this.busy;
    }

    get showReview() {
        return !this.completed && this.item;
    }

    get options() {
        return this.candidates.map(row => ({
            value: row.Id,
            label: [row.Job_Title__c || row.Name, row.Name, row.Applied_Date__c, row.Stage__c]
                .filter(Boolean).join(' · ')
        }));
    }

    get noMatches() {
        return !this.candidates.length;
    }

    get targetId() {
        return this.target?.Id;
    }

    get nextStage() {
        return this.item?.Suggested_Stage__c || this.target?.Stage__c;
    }

    get approvalDisabled() {
        return this.busy || !this.target;
    }

    handleError(error) {
        this.error = error?.body?.message || error?.message || 'The request failed.';
    }

    async refresh() {
        this.busy = true;
        this.error = undefined;
        this.item = undefined;
        this.target = undefined;
        try {
            this.rows = (await queue({ completed: this.completed })).map(row => {
                const id = row.Source_Record_Key__c?.match(/^gmail:([0-9a-f]{1,16})$/)?.[1];
                return { ...row, source: id && `https://mail.google.com/mail/u/0/#all/${id}`,
                    recordUrl: row.Job_Application__c && `/lightning/r/Job_Application__c/${row.Job_Application__c}/view` };
            });
        } catch (error) {
            this.rows = [];
            this.handleError(error);
        } finally {
            this.busy = false;
        }
    }

    toggle(event) {
        this.completed = event.target.checked;
        this.notice = undefined;
        this.refresh();
    }

    async preview(event) {
        this.busy = true;
        this.error = undefined;
        this.notice = undefined;
        this.target = undefined;
        this.item = undefined;
        const id = event.currentTarget.dataset.id;
        try {
            this.candidates = await matches({ updateId: id });
            this.item = this.rows.find(row => row.Id === id);
        } catch (error) {
            this.handleError(error);
        } finally {
            this.busy = false;
        }
    }

    select(event) {
        const row = this.candidates.find(candidate => candidate.Id === event.detail.value);
        this.target = row && { ...row, recordUrl: `/lightning/r/Job_Application__c/${row.Id}/view` };
    }

    async confirm() {
        if (this.approvalDisabled) return;
        this.busy = true;
        this.error = undefined;
        try {
            this.notice = await approve({
                updateId: this.item.Id,
                applicationId: this.target.Id,
                expectedApplicationVersion: this.target.SystemModstamp,
                expectedUpdateVersion: this.item.SystemModstamp
            });
            await this.refresh();
        } catch (error) {
            this.handleError(error);
        } finally {
            this.busy = false;
        }
    }
}
