public without sharing class ShipmentSlackAlertQueueable
    implements Queueable, Database.AllowsCallouts {
    private static final Integer MAX_ATTEMPTS = 3;
    private static final Integer MAX_MESSAGE_LENGTH = 38000;
    private static final Integer ERROR_FIELD_LENGTH = 255;

    private List<Id> shipmentIds;
    private Integer attemptNumber;

    public ShipmentSlackAlertQueueable(List<Id> shipmentIds, Integer attemptNumber) {
        this.shipmentIds = shipmentIds == null
            ? new List<Id>()
            : new List<Id>(shipmentIds);
        this.attemptNumber = attemptNumber == null ? 1 : attemptNumber;
    }

    public void execute(QueueableContext context) {
        System.debug(
            LoggingLevel.INFO,
            'Slack alert queueable started. Attempt=' + attemptNumber +
            ', requestedShipmentCount=' + shipmentIds.size()
        );
        if (shipmentIds.isEmpty()) {
            System.debug(LoggingLevel.INFO, 'Slack alert skipped: no shipment IDs.');
            return;
        }

        List<Shipment__c> shipments = [
            SELECT Id, Risk_Score__c, Risk_Band__c, Scoring_Error__c
            FROM Shipment__c
            WHERE Id IN :shipmentIds
                AND Risk_Band__c = 'High'
        ];
        if (shipments.isEmpty()) {
            System.debug(
                LoggingLevel.INFO,
                'Slack alert skipped: no requested shipments are currently High risk.'
            );
            return;
        }

        System.debug(
            LoggingLevel.INFO,
            'Preparing Slack alert. Attempt=' + attemptNumber +
            ', highRiskShipmentCount=' + shipments.size()
        );
        Set<Id> activeShipmentIds = new Map<Id, Shipment__c>(shipments).keySet();
        Map<Id, List<Finding__c>> findingsByShipment = new Map<Id, List<Finding__c>>();
        for (Finding__c finding : [
            SELECT Shipment__c, Check__c, Finding_Type__c, Points__c
            FROM Finding__c
            WHERE Shipment__c IN :activeShipmentIds
            ORDER BY Shipment__c, Points__c DESC NULLS LAST
        ]) {
            List<Finding__c> topFindings = findingsByShipment.get(finding.Shipment__c);
            if (topFindings == null) {
                topFindings = new List<Finding__c>();
                findingsByShipment.put(finding.Shipment__c, topFindings);
            }
            if (topFindings.size() < 3) {
                topFindings.add(finding);
            }
        }

        String message = buildMessage(shipments, findingsByShipment);
        if (message.length() > MAX_MESSAGE_LENGTH) {
            System.debug(
                LoggingLevel.ERROR,
                'Slack alert rejected: message exceeds supported length. ' +
                'Attempt=' + attemptNumber +
                ', shipmentCount=' + shipments.size() +
                ', messageLength=' + message.length()
            );
            recordFinalFailure(
                shipments,
                'Slack alert message exceeded the supported message length.'
            );
            return;
        }

        HttpRequest request = new HttpRequest();
        request.setEndpoint('callout:Clean_Chain_Slack');
        request.setMethod('POST');
        request.setHeader('Content-Type', 'application/json');
        request.setBody(JSON.serialize(new Map<String, Object>{
            'text' => message
        }));

        HttpResponse response;
        try {
            response = new Http().send(request);
        } catch (CalloutException error) {
            System.debug(
                LoggingLevel.ERROR,
                'Slack alert callout exception. Attempt=' + attemptNumber +
                ', shipmentCount=' + shipments.size() +
                ', exceptionType=' + error.getTypeName()
            );
            handleFailure(shipments, 'callout exception (' + error.getTypeName() + ')');
            return;
        }

        Integer statusCode = response.getStatusCode();
        System.debug(
            statusCode >= 200 && statusCode < 300
                ? LoggingLevel.INFO
                : LoggingLevel.ERROR,
            'Slack alert callout response. Attempt=' + attemptNumber +
            ', shipmentCount=' + shipments.size() +
            ', statusCode=' + statusCode
        );
        if (statusCode < 200 || statusCode >= 300) {
            handleFailure(
                shipments,
                'HTTP ' + String.valueOf(statusCode)
            );
        }
    }

    private static String buildMessage(
        List<Shipment__c> shipments,
        Map<Id, List<Finding__c>> findingsByShipment
    ) {
        String baseUrl = URL.getOrgDomainUrl().toExternalForm();
        List<String> lines = new List<String>{
            'Clean Chain High-risk shipment alerts'
        };

        for (Shipment__c shipment : shipments) {
            List<String> findingSummaries = new List<String>();
            List<Finding__c> findings = findingsByShipment.get(shipment.Id);
            if (findings != null) {
                for (Finding__c finding : findings) {
                    String findingType = String.isBlank(finding.Finding_Type__c)
                        ? ''
                        : finding.Finding_Type__c + ' ';
                    findingSummaries.add(
                        findingType + finding.Check__c + ':' +
                        String.valueOf(finding.Points__c)
                    );
                }
            }

            String topFindings = findingSummaries.isEmpty()
                ? 'none'
                : String.join(findingSummaries, ', ');
            String recordUrl = baseUrl + '/lightning/r/Shipment__c/' +
                shipment.Id + '/view';
            lines.add(
                'Shipment ' + shipment.Id +
                ' | Score ' + String.valueOf(shipment.Risk_Score__c) +
                ' | Band High | Top findings: ' + topFindings +
                ' | ' + recordUrl
            );
        }
        return String.join(lines, '\n');
    }

    private void handleFailure(List<Shipment__c> shipments, String reason) {
        System.debug(
            LoggingLevel.WARN,
            'Slack alert attempt failed. Attempt=' + attemptNumber +
            ', shipmentCount=' + shipments.size() +
            ', reason=' + reason
        );
        if (attemptNumber < MAX_ATTEMPTS) {
            try {
                System.enqueueJob(
                    new ShipmentSlackAlertQueueable(
                        new List<Id>(new Map<Id, Shipment__c>(shipments).keySet()),
                        attemptNumber + 1
                    )
                );
                System.debug(
                    LoggingLevel.INFO,
                    'Slack alert retry queued. NextAttempt=' +
                    (attemptNumber + 1) +
                    ', shipmentCount=' + shipments.size()
                );
                return;
            } catch (System.AsyncException error) {
                System.debug(
                    LoggingLevel.ERROR,
                    'Slack alert retry could not be scheduled. ' +
                    'Attempt=' + attemptNumber +
                    ', exceptionType=' + error.getTypeName()
                );
                reason += '; retry could not be scheduled';
            }
        }

        System.debug(
            LoggingLevel.ERROR,
            'Slack alert exhausted retries. Attempt=' + attemptNumber +
            ', shipmentCount=' + shipments.size()
        );
        recordFinalFailure(
            shipments,
            'Slack alert failed after ' + attemptNumber + ' attempts: ' + reason
        );
    }

    private static void recordFinalFailure(
        List<Shipment__c> shipments,
        String failure
    ) {
        List<Shipment__c> updates = new List<Shipment__c>();
        for (Shipment__c shipment : shipments) {
            String message = String.isBlank(shipment.Scoring_Error__c)
                ? failure
                : shipment.Scoring_Error__c + ' | ' + failure;
            if (message.length() > ERROR_FIELD_LENGTH) {
                message = message.substring(0, ERROR_FIELD_LENGTH);
            }
            updates.add(new Shipment__c(
                Id = shipment.Id,
                Scoring_Error__c = message
            ));
        }
        if (!updates.isEmpty()) {
            update updates;
        }
    }
}
