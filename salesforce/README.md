# Clean Chain: Salesforce data model (Step 2)

Source-format SFDX project. Deploys to a free Developer Edition org.

## Data model

    Site__c  <--lookup--  Shipment__c  --master-detail-->  Finding__c  --lookup--> Site__c
                              ^
                              |-- lookup from standard Case (Shipment__c, Risk_Score__c, Evidence_Hash__c)

| Object | Purpose | Key fields |
|---|---|---|
| `Site__c` | Licensed plant or unlisted site | `Site_Ref__c` (external ID), `Location__c`, `Site_Type__c`, `Latest_Change_Index__c`, `Change_Source__c` |
| `Shipment__c` | Declared shipment + latest assessment | `Shipment_Ref__c` (external ID), `Destination__c`, `Paperwork_Valid__c`, `Risk_Score__c`, `Risk_Band__c`, `Evidence_Hash__c`, `Evidence_Key__c`, `Status__c` |
| `Finding__c` | One explainable reason behind a score | `Check__c`, `Points__c`, `Reason__c`, `Site__c` |
| `Case` (standard) | The inspector's work item | `Shipment__c`, `Risk_Score__c`, `Evidence_Hash__c` |

`Shipment__c.Evidence_Hash__c` and `Evidence_Key__c` keep the latest report's SHA-256 and optional S3 object key. Re-scoring replaces the current `Finding__c` children; the immutable evidence report remains in S3.

Design reasons:
- **External IDs** (`Shipment_Ref__c`, `Site_Ref__c`) let the AWS pipeline upsert idempotently in Step 5, so retries never create duplicates.
- **Finding is master-detail** to Shipment: it inherits sharing, deletes with its parent, and can roll up later.
- **Shipment is `Private`**; inspectors get access through a permission set with View All, so access is explicit and auditable.
- **Standard Case** is reused so inspectors get queues, assignment, and reporting without custom build.

## Permission sets
- `Clean_Chain_Inspector`: reads everything, can change only shipment status and the case fields.
- `Clean_Chain_Integration`: full access for the AWS service user. Assign to an integration user only, never to people.

## Lambda scoring integration

`CleanChainScoringService.scoreShipment(shipmentRecordId, requestJson)` sends the supplied JSON unchanged to the `CleanChain_Lambda` Named Credential. It checks that request and response `shipment_id` values match `Shipment_Ref__c`, validates the returned score, band, hash, timestamp, findings, and optional `paper_findings`, then updates the Shipment and replaces its current Findings. Satellite/route findings and paperwork findings are saved together as `Finding__c` rows, distinguished by `Finding_Type__c`; older Lambda responses without `paper_findings` remain supported. Optional request fields such as `paperwork` pass through unchanged.

The current Salesforce Shipment model doesn't store route points or the position log. Pass the complete request JSON from the system that has those data; the Apex callout doesn't store that GPS payload in Salesforce. The request must contain a `shipment_id` matching the Salesforce record's `Shipment_Ref__c`. The response contract is `shipment_id`, `score`, `band`, `findings` (`check`, `value`, `weight`, `points`, `reason`), `sha256`, `scored_at`, and optional `evidence_key`.

`ShipmentScoringTrigger` queues every inserted Shipment, or a Shipment whose `Scoring_Status__c` changes to `Pending`. Its before-trigger context commits `Scoring` as part of the initiating record write, then the after-trigger enqueues one `Database.AllowsCallouts` Queueable per Shipment. This ordering avoids DML before a callout in the Queueable. The Queueable calls `CleanChainScoringService`, then marks the Shipment `Scored`. An insert or retry without scoring JSON is marked `Failed` with a validation message instead of making a callout.

The worker's Finalizer records unexpected job failures. Failed scoring requests increment `Scoring_Attempts__c`, save a truncated error in `Scoring_Error__c`, set `Scoring_Status__c` to `Failed`, and retry up to three times after the initial attempt, with a one-minute delay. A blank input is a non-retryable validation failure. Setting the status to `Pending` for a new manual run resets the attempts and clears the previous error; the before trigger changes it to `Scoring` before enqueueing. During retry processing, the previous `Failed` state remains until the retry succeeds or fails. Inspector permissions allow setting the status and reading the result/error, but hide the raw scoring JSON.

`ShipmentRiskCaseTrigger` creates a standard Case when a scored Shipment first enters the `High` band and has no open related Case. Re-scoring an already-High Shipment doesn't create another Case; an open Case also prevents duplicates after a later transition into High.

### Credential setup

The committed Named Credential targets the supplied Function URL, which is in **`eu-north-1`** (not the originally mentioned `eu-west-1`). It uses AWS Signature Version 4 with the AWS service name `lambda` and region `eu-north-1`.

1. In AWS, configure the Function URL with `AWS_IAM` authentication. Create a dedicated IAM user for Salesforce invocation and attach an inline policy scoped to the function:

   ```json
   {
     "Version": "2012-10-17",
     "Statement": [
       {
         "Effect": "Allow",
         "Action": "lambda:InvokeFunctionUrl",
         "Resource": "arn:aws:lambda:eu-north-1:848308063802:function:cleanchain-score",
         "Condition": {
           "StringEquals": {
             "lambda:FunctionUrlAuthType": "AWS_IAM"
           }
         }
       },
       {
         "Effect": "Allow",
         "Action": "lambda:InvokeFunction",
         "Resource": "arn:aws:lambda:eu-north-1:848308063802:function:cleanchain-score",
         "Condition": {
           "Bool": {
             "lambda:InvokedViaFunctionUrl": "true"
           }
         }
       }
     ]
   }
   ```

   Generate a dedicated access key for this user; don't use an administrator's credentials.
2. The organization SCP must also permit those invocation actions. The prior `lambda:ListFunctions` denial doesn't prove invocation is denied, but the management-account admin must confirm that `lambda:InvokeFunctionUrl` and `lambda:InvokeFunction` aren't explicitly denied.
3. Deploy the Salesforce metadata below. In Salesforce Setup, open **Security > Named Credentials > External Credentials > Clean Chain Lambda AWS**, configure the named principal's AWS credentials, and assign `Clean_Chain_Integration` only to the authorized integration user. Store the access key and secret in the Salesforce credential UI, never in source control. Rotate the AWS key periodically.
4. The Lambda URL's `AWS_IAM` authentication is safer than a shared API key on a public Function URL. A Function URL doesn't natively validate API keys; `NONE` requires public invocation and custom key checking inside the Lambda.

### Validate and deploy

From the workspace root, log in to the Developer Edition org if needed, then run the focused mocked tests in a check-only deployment:

```bash
cd salesforce
sf project deploy start --dry-run --manifest scoring-automation-package.xml --target-org cleanchain --test-level RunSpecifiedTests --tests CleanChainScoringServiceTest --tests ShipmentScoringAutomationTest
```

After the check-only deployment and tests pass, deploy with:

```bash
sf project deploy start --manifest scoring-automation-package.xml --target-org cleanchain --test-level RunSpecifiedTests --tests CleanChainScoringServiceTest --tests ShipmentScoringAutomationTest
```

The Apex tests use `HttpCalloutMock` and do not call AWS.

### Manual asynchronous scoring test

Ensure `TRUCK-4471` has a valid request in `Scoring_Input_Json__c`, for example `{"demo":"truck_4471","shipment_id":"TRUCK-4471"}`. Then edit the Shipment and set `Scoring_Status__c` to `Pending`. The before trigger immediately changes the status to `Scoring`, clears the previous error, and resets attempts to 0. The async job should then set it to `Scored`; `Risk_Score__c`, `Risk_Band__c`, `Evidence_Hash__c`, `Evidence_Key__c`, and `Last_Scored__c` should update, and related `Finding__c` rows should be replaced. If scoring fails, expect `Failed`, an error message, and an incremented attempt count; retries run after one minute, up to three retries. A successful call writes an evidence report to S3. `ShipmentRiskCaseTrigger` creates a Case only if the result becomes High and no open related Case exists.

Expected: the Shipments tab shows TRUCK-4471 at 87.7 (High) with four findings and an open Case, and TRUCK-2208 at 0.0 (Low).

## Status
The full check-only deployment and the real deployment passed **60/60 Apex tests**. Deployment ID `0Afg700000ObwIXCAZ` validated and deployed the Slack alert classes, Slack credential metadata, Shipment Findings layout, LWC and Leaflet static resource, CSP Trusted Site, report folder, dashboard folder, and permission-set updates.

## Not included
The report and dashboard definitions could not be created reliably as metadata in this org; create them manually as described below. The public OSM tile server is suitable only for light use and should be replaced by a production tile provider before launch.

### Slack setup
1. In Salesforce Setup, open **Security > Named Credentials > External Credentials > Clean Chain Slack**.
2. Open the `SlackPrincipal` named principal and enter the Slack Incoming Webhook URL in the endpoint/URL field. Do not commit or print the URL.
3. Assign `Clean_Chain_Integration` to the authorized integration user.
4. Add the Slack channel in Slack's incoming webhook configuration.

### Shipment record page
1. Open Setup, go to **Object Manager > Shipment > Lightning Record Pages**.
2. Edit or create the Shipment record page.
3. Add the `cleanChainRouteMap` custom component to the main region.
4. Activate the page for the appropriate record page assignments.
5. Confirm the Findings related list shows `Finding Type`, `Check`, `Points`, and `Reason`.

### Reports and dashboard
The Clean Chain Report Folder and Dashboard Folder are deployed. Create these manually in Salesforce:
1. **High-band shipments in the last 30 days**
2. **Shipments by band by week**
3. **Finding__c grouped by check and summed by points for High-band shipments**
4. **Open Cases from High-band shipments**
5. Dashboard **Clean Chain Overview** with High count, band split, top finding checks, open Cases count, and 10 latest High shipments.
