import handoffCounts from '@salesforce/apex/CareerHubUpdateHandoff.handoffCounts';
import { LightningElement, wire } from 'lwc';
import { getObjectInfo } from 'lightning/uiObjectInfoApi';
import ACCOUNT from '@salesforce/schema/Account';
import matchingEmployers from '@salesforce/apex/CareerHubApplicationUpdate.matchingEmployers';
import JOB_APPLICATION from '@salesforce/schema/Job_Application__c';
import queue from '@salesforce/apex/CareerHubApplicationUpdate.queue';
import matches from '@salesforce/apex/CareerHubApplicationUpdate.matches';
import canStartHandoff from '@salesforce/customPermission/Career_Hub_Start_Update_Handoff';
import startHandoff from '@salesforce/apex/CareerHubUpdateHandoff.startHandoff';
import handoffStatus from '@salesforce/apex/CareerHubUpdateHandoff.handoffStatus';
import dismissedHistory from '@salesforce/apex/CareerHubApplicationUpdate.dismissedHistory';
import dismiss from '@salesforce/apex/CareerHubApplicationUpdate.dismiss';
import resolveEmployer from '@salesforce/apex/CareerHubApplicationUpdate.resolveEmployer';
import approve from '@salesforce/apex/CareerHubApplicationUpdate.approve';

export default class CareerHubUpdateReview extends LightningElement {
    @wire(getObjectInfo, { objectApiName: JOB_APPLICATION })
    applicationInfo;

    @wire(getObjectInfo, { objectApiName: ACCOUNT })
    accountInfo;

    employerId;
    employerMatchCount;
    creatingEmployer = false;
    creatingApplication = false;
    savingApplication = false;
    rows = [];
    candidates = [];
    item;
    target;
    completed = false;
    showDismissed = false;
    resolutionAccount;
    dismissalReason;
    dismissing = false;
    busy = false;
    error;
    notice;
    handoffMessage;
    handoffPending = false;
    handoffTimer;
    monitorGeneration = 0;
    cloudHistoryUrl = 'https://console.cloud.google.com/run/jobs?project=career-hub-512720';

    get canStartHandoff() {
        return canStartHandoff === true;
    }

    get handoffDisabled() {
        return this.handoffPending || this.busy;
    }

    disconnectedCallback() {
        this.monitorGeneration++;
        clearTimeout(this.handoffTimer);
        this.handoffPending = false;
    }

    async runHandoff() {
        if (!this.canStartHandoff || this.handoffDisabled) return;
        const generation = ++this.monitorGeneration;
        this.handoffPending = true;
        this.handoffMessage = 'Starting the staging job…';
        try {
            const operation = await startHandoff();
            if (generation !== this.monitorGeneration) return;
            this.handoffMessage = 'Run started. Waiting for Cloud Run…';
            this.monitor(operation, generation, 0);
        } catch (error) {
            if (generation !== this.monitorGeneration) return;
            this.handoffPending = false;
            this.handoffMessage = error?.body?.message || 'Could not confirm the run. Check Cloud Run before retrying.';
        }
    }

    monitor(operation, generation, attempt) {
        this.handoffTimer = setTimeout(async () => {
            if (generation !== this.monitorGeneration) return;
            try {
                const status = await handoffStatus({ operation });
                if (generation !== this.monitorGeneration) return;
                if (status === 'Running' && attempt < 17) {
                    this.monitor(operation, generation, attempt + 1);
                    return;
                }
                if (status === 'Completed' || status === 'Failed') {
                    const outcome = status === 'Completed' ? 'Run succeeded.' : 'Run failed.';
                    this.handoffMessage = `${outcome} Loading staging counts…`;
                    if (status === 'Completed' && !this.busy && !this.item && !this.savingApplication) {
                        await this.refresh();
                    }
                    this.readHandoffCounts(operation, generation, outcome, 0);
                    return;
                }
                this.handoffMessage = 'The run is still in progress. Check Cloud Run history for the result.';
            } catch {
                if (generation !== this.monitorGeneration) return;
                this.handoffMessage = 'Run started, but Salesforce could not check its status. Check Cloud Run history before retrying.';
            }
            if (generation === this.monitorGeneration) this.handoffPending = false;
        }, 10000);
    }

    async readHandoffCounts(operation, generation, outcome, attempt) {
        if (generation !== this.monitorGeneration) return;
        const fallback = `${outcome} Open Cloud Run history for staging counts and details.`;
        try {
            const counts = await handoffCounts({ operation });
            if (generation !== this.monitorGeneration) return;
            if (!counts && attempt < 2) {
                this.handoffTimer = setTimeout(
                    () => this.readHandoffCounts(operation, generation, outcome, attempt + 1), 5000
                );
                return;
            }
            this.handoffMessage = counts
                ? `${outcome} Staged: ${counts.staged}; already staged: ${counts.alreadyStaged}; skipped: ${counts.skipped}; duplicate sheet rows: ${counts.duplicateRows}.`
                : fallback;
        } catch {
            if (generation !== this.monitorGeneration) return;
            this.handoffMessage = fallback;
        }
        this.handoffPending = false;
    }

    renderedCallback() {
        if (!this.focusReviewPreview) return;
        const section = this.template.querySelector('[data-review-preview]');
        if (!section) return;
        this.focusReviewPreview = false;
        section.focus();
        section.scrollIntoView({ block: 'nearest' });
    }

    connectedCallback() {
        this.refresh();
    }

    get empty() {
        return !this.rows.length && !this.busy;
    }

    get showReview() {
        return !this.completed && !this.showDismissed && this.item;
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

    get reviewControlsDisabled() {
        return this.busy || this.savingApplication;
    }

    get canCreateApplication() {
        return Boolean(this.employerName) && this.applicationInfo.data?.createable === true && !this.creatingApplication;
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
        this.creatingApplication = false;
        this.dismissing = false;
        this.resolutionAccount = undefined;
        this.item = undefined;
        this.target = undefined;
        try {
            const rows = this.showDismissed ? await dismissedHistory() : await queue({ completed: this.completed });
            this.rows = rows.map(row => {
                const id = row.Source_Record_Key__c?.match(/^gmail:([0-9a-f]{1,16})$/)?.[1];
                return { ...row, employerDisplay: row.Resolved_Employer__r?.Name || row.Employer_Name__c,
                    dismissedBy: row.Dismissed_By__r?.Name, source: id && `https://mail.google.com/mail/u/0/#all/${id}`,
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
        this.showDismissed = false;
        this.notice = undefined;
        this.refresh();
    }

    toggleDismissed(event) {
        this.showDismissed = event.target.checked;
        this.completed = false;
        this.notice = undefined;
        this.refresh();
    }

    selectResolutionAccount(event) {
        this.resolutionAccount = event.detail.recordId;
    }

    get resolveDisabled() {
        return this.reviewControlsDisabled || !this.resolutionAccount;
    }

    get dismissDisabled() {
        return this.reviewControlsDisabled || !this.dismissalReason?.trim();
    }

    async saveEmployerResolution() {
        if (this.resolveDisabled) return;
        const updateId = this.item.Id;
        this.busy = true;
        this.error = undefined;
        try {
            await resolveEmployer({ updateId, accountId: this.resolutionAccount,
                expectedVersion: this.item.SystemModstamp });
            this.notice = 'Employer resolved. The update still needs approval.';
            await this.refresh();
            this.item = this.rows.find(row => row.Id === updateId);
            if (this.item) {
                this.candidates = [];
                this.candidates = await matches({ updateId });
                this.focusReviewPreview = true;
            }
        } catch (error) {
            this.handleError(error);
        } finally {
            this.busy = false;
        }
    }

    openDismissal() {
        this.dismissalReason = '';
        this.dismissing = true;
    }

    cancelDismissal() {
        this.dismissing = false;
    }

    changeDismissalReason(event) {
        this.dismissalReason = event.detail.value;
    }

    async confirmDismissal() {
        if (this.dismissDisabled) return;
        this.busy = true;
        this.error = undefined;
        try {
            await dismiss({ updateId: this.item.Id, reason: this.dismissalReason,
                expectedVersion: this.item.SystemModstamp });
            this.notice = 'Update dismissed. No job application was changed.';
            await this.refresh();
        } catch (error) {
            this.handleError(error);
        } finally {
            this.busy = false;
        }
    }

    async preview(event) {
        this.busy = true;
        this.error = undefined;
        this.notice = undefined;
        this.target = undefined;
        this.creatingApplication = false;
        this.dismissing = false;
        this.resolutionAccount = undefined;
        this.item = undefined;
        const id = event.currentTarget.dataset.id;
        try {
            this.candidates = await matches({ updateId: id });
            this.item = this.rows.find(row => row.Id === id);
            this.focusReviewPreview = Boolean(this.item);
        } catch (error) {
            this.handleError(error);
        } finally {
            this.busy = false;
        }
    }

    get canCreateEmployer() {
        return Boolean(this.employerName) && this.employerMatchCount === 0 &&
            this.accountInfo.data?.createable === true && !this.creatingEmployer;
    }

    get employerName() {
        return this.item?.employerDisplay?.trim();
    }

    get multipleEmployers() {
        return this.employerMatchCount > 1;
    }

    async openCreateApplication() {
        this.notice = undefined;
        this.error = undefined;
        this.employerId = undefined;
        this.employerMatchCount = undefined;
        this.creatingEmployer = false;
        this.busy = true;
        try {
            const employers = await matchingEmployers({ updateId: this.item.Id });
            this.employerMatchCount = employers.length;
            if (employers.length === 1) this.employerId = employers[0].Id;
        } catch (error) {
            this.handleError(error);
        } finally {
            this.creatingApplication = true;
            this.busy = false;
        }
    }

    cancelCreateApplication() {
        this.creatingApplication = false;
        this.creatingEmployer = false;
    }

    openCreateEmployer() {
        this.creatingEmployer = true;
    }

    cancelCreateEmployer() {
        this.creatingEmployer = false;
    }

    employerCreated(event) {
        this.employerId = event.detail.id;
        this.employerMatchCount = 1;
        this.creatingEmployer = false;
        this.savingApplication = false;
        this.notice = 'Employer Account created and selected. Save the application to continue.';
    }

    beginApplicationSave(event) {
        if (this.savingApplication) {
            event.preventDefault();
            return;
        }
        this.savingApplication = true;
    }

    endApplicationSave() {
        this.savingApplication = false;
    }

    async applicationCreated(event) {
        const createdId = event.detail.id;
        this.creatingApplication = false;
        this.savingApplication = false;
        this.busy = true;
        this.notice = 'Application created. The staged update is still pending.';
        try {
            this.candidates = await matches({ updateId: this.item.Id });
            this.selectTarget(createdId);
            if (!this.target) {
                this.notice += ' Check that the saved employer matches the update before approving.';
            }
        } catch (error) {
            this.handleError(error);
            this.notice += ' Reopen the review to reload matching applications.';
        } finally {
            this.busy = false;
        }
    }

    select(event) {
        this.selectTarget(event.detail.value);
    }

    selectTarget(id) {
        const row = this.candidates.find(candidate => candidate.Id === id);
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
