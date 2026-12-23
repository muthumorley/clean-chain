@IsTest
private class ShipmentSlackAlertTest {
    private static final String EVIDENCE_HASH =
        'eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee';

    private class SlackMock implements HttpCalloutMock {
        private List<Integer> statusCodes;
        private Integer callCount = 0;
        private List<String> messages = new List<String>();
        private Boolean throwCalloutException = false;

        SlackMock(List<Integer> statusCodes) {
            this.statusCodes = statusCodes;
        }

        SlackMock(List<Integer> statusCodes, Boolean throwCalloutException) {
            this.statusCodes = statusCodes;
            this.throwCalloutException = throwCalloutException;
        }

        public HttpResponse respond(HttpRequest request) {
            System.assertEquals('callout:Clean_Chain_Slack', request.getEndpoint());
            System.assertEquals('POST', request.getMethod());
            System.assertEquals('application/json', request.getHeader('Content-Type'));

            Map<String, Object> payload =
                (Map<String, Object>) JSON.deserializeUntyped(request.getBody());
            messages.add((String) payload.get('text'));

            Integer responseIndex = callCount;
            callCount++;
            if (throwCalloutException) {
                throw new CalloutException('Slack unavailable');
            }
            if (responseIndex >= statusCodes.size()) {
                responseIndex = statusCodes.size() - 1;
            }

            HttpResponse response = new HttpResponse();
            response.setStatusCode(statusCodes[responseIndex]);
            response.setBody('ok');
            return response;
        }
    }

    private static List<Shipment__c> createShipments(
        Integer count,
        String initialBand
    ) {
        List<Shipment__c> shipments = new List<Shipment__c>();
        for (Integer indexValue = 0; indexValue < count; indexValue++) {
            shipments.add(new Shipment__c(
                Shipment_Ref__c = 'SLACK-' + initialBand + '-' + indexValue,
                Risk_Band__c = initialBand,
                Risk_Score__c = 25,
                Evidence_Hash__c = EVIDENCE_HASH
            ));
        }

        Boolean wasSuppressed = ShipmentScoringTriggerHandler.suppressAutomation;
        ShipmentScoringTriggerHandler.suppressAutomation = true;
        try {
            insert shipments;
        } finally {
            ShipmentScoringTriggerHandler.suppressAutomation = wasSuppressed;
        }
        return shipments;
    }

    private static void markHigh(List<Shipment__c> shipments) {
        List<Shipment__c> updates = new List<Shipment__c>();
        for (Shipment__c shipment : shipments) {
            updates.add(new Shipment__c(
                Id = shipment.Id,
                Risk_Band__c = 'High',
                Risk_Score__c = 88,
                Evidence_Hash__c = EVIDENCE_HASH
            ));
        }
        update updates;
    }

    @IsTest
    static void sendsHighTransitionOnceWithTopFindingsFromBothTypes() {
        Shipment__c shipment = createShipments(1, 'Low')[0];
        insert new List<Finding__c>{
            new Finding__c(
                Shipment__c = shipment.Id,
                Check__c = 'no_arrival',
                Finding_Type__c = 'Paperwork',
                Points__c = 95
            ),
            new Finding__c(
                Shipment__c = shipment.Id,
                Check__c = 'Route Deviation',
                Finding_Type__c = 'Satellite/Route',
                Points__c = 80
            ),
            new Finding__c(
                Shipment__c = shipment.Id,
                Check__c = 'receipt_mismatch',
                Finding_Type__c = 'Paperwork',
                Points__c = 70
            ),
            new Finding__c(
                Shipment__c = shipment.Id,
                Check__c = 'broker_chain',
                Finding_Type__c = 'Paperwork',
                Points__c = 60
            )
        };
        SlackMock mock = new SlackMock(new List<Integer>{ 200 });
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        markHigh(new List<Shipment__c>{ shipment });
        System.assertEquals(1, Limits.getQueueableJobs());
        update new Shipment__c(Id = shipment.Id, Risk_Score__c = 89);
        System.assertEquals(1, Limits.getQueueableJobs());
        Test.stopTest();

        System.assertEquals(1, mock.callCount);
        System.assert(mock.messages[0].contains(String.valueOf(shipment.Id)));
        System.assert(mock.messages[0].contains('Band High'));
        System.assert(mock.messages[0].contains('Paperwork no_arrival:95'));
        System.assert(mock.messages[0].contains('Satellite/Route Route Deviation:80'));
        System.assert(mock.messages[0].contains('Paperwork receipt_mismatch:70'));
        System.assertEquals(false, mock.messages[0].contains('broker_chain:60'));
        System.assert(
            mock.messages[0].contains(
                '/lightning/r/Shipment__c/' + shipment.Id + '/view'
            )
        );
        System.assertEquals(1, [
            SELECT COUNT()
            FROM Case
            WHERE Shipment__c = :shipment.Id
                AND IsClosed = false
        ]);
    }

    @IsTest
    static void doesNotAlertForLowOrMediumBands() {
        List<Shipment__c> shipments = new List<Shipment__c>();
        shipments.addAll(createShipments(1, 'Low'));
        shipments.addAll(createShipments(1, 'Medium'));
        SlackMock mock = new SlackMock(new List<Integer>{ 200 });
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        update new List<Shipment__c>{
            new Shipment__c(Id = shipments[0].Id, Risk_Score__c = 20),
            new Shipment__c(Id = shipments[1].Id, Risk_Score__c = 50)
        };
        System.assertEquals(0, Limits.getQueueableJobs());
        Test.stopTest();

        System.assertEquals(0, mock.callCount);
    }

    @IsTest
    static void firstFailureSchedulesRetryWithoutBreakingShipmentScoring() {
        Shipment__c shipment = createShipments(1, 'Low')[0];
        SlackMock mock = new SlackMock(new List<Integer>{ 503 });
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        markHigh(new List<Shipment__c>{ shipment });
        Test.stopTest();

        Shipment__c shipmentAfterFirstFailure = [
            SELECT Risk_Score__c, Risk_Band__c, Scoring_Error__c
            FROM Shipment__c
            WHERE Id = :shipment.Id
        ];
        System.assertEquals(88, shipmentAfterFirstFailure.Risk_Score__c);
        System.assertEquals('High', shipmentAfterFirstFailure.Risk_Band__c);
        System.assert(
            shipmentAfterFirstFailure.Scoring_Error__c.contains('HTTP 503')
        );
        System.assertEquals(1, mock.callCount);
    }

    @IsTest
    static void calloutExceptionSchedulesRetryAndDoesNotChangeScoring() {
        Shipment__c shipment = createShipments(1, 'Low')[0];
        SlackMock mock = new SlackMock(
            new List<Integer>{ 503 },
            true
        );
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        markHigh(new List<Shipment__c>{ shipment });
        Test.stopTest();

        Shipment__c shipmentAfterFailure = [
            SELECT Risk_Score__c, Risk_Band__c
            FROM Shipment__c
            WHERE Id = :shipment.Id
        ];
        System.assertEquals(88, shipmentAfterFailure.Risk_Score__c);
        System.assertEquals('High', shipmentAfterFailure.Risk_Band__c);
        System.assert(mock.callCount >= 1);
    }

    @IsTest
    static void finalFailureRecordsErrorAfterThreeAttempts() {
        Shipment__c shipment = createShipments(1, 'Low')[0];
        Boolean wasSuppressed = ShipmentSlackAlertHandler.suppressEnqueue;
        ShipmentSlackAlertHandler.suppressEnqueue = true;
        try {
            markHigh(new List<Shipment__c>{ shipment });
        } finally {
            ShipmentSlackAlertHandler.suppressEnqueue = wasSuppressed;
        }

        SlackMock mock = new SlackMock(new List<Integer>{ 503 });
        Test.setMock(HttpCalloutMock.class, mock);
        Test.startTest();
        System.enqueueJob(
            new ShipmentSlackAlertQueueable(new List<Id>{ shipment.Id }, 3)
        );
        Test.stopTest();

        Shipment__c failedAlert = [
            SELECT Risk_Score__c, Risk_Band__c, Scoring_Error__c
            FROM Shipment__c
            WHERE Id = :shipment.Id
        ];
        System.assertEquals(88, failedAlert.Risk_Score__c);
        System.assertEquals('High', failedAlert.Risk_Band__c);
        System.assert(
            failedAlert.Scoring_Error__c.contains(
                'Slack alert failed after 3 attempts'
            )
        );
        System.assertEquals(1, mock.callCount);
    }

    @IsTest
    static void oneQueueableAndCalloutHandlesTwoHundredShipments() {
        List<Shipment__c> shipments = createShipments(200, 'Low');
        SlackMock mock = new SlackMock(new List<Integer>{ 200 });
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        markHigh(shipments);
        System.assertEquals(1, Limits.getQueueableJobs());
        Test.stopTest();

        System.assertEquals(1, mock.callCount);
        for (Shipment__c shipment : shipments) {
            System.assert(mock.messages[0].contains(String.valueOf(shipment.Id)));
        }
    }

    @IsTest
    static void skipsAlertIfShipmentIsNoLongerHighWhenQueueableRuns() {
        Shipment__c shipment = createShipments(1, 'Low')[0];
        SlackMock mock = new SlackMock(new List<Integer>{ 200 });
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        markHigh(new List<Shipment__c>{ shipment });
        update new Shipment__c(Id = shipment.Id, Risk_Band__c = 'Low');
        Test.stopTest();

        System.assertEquals(0, mock.callCount);
    }

    @IsTest
    static void emptyQueueableDoesNothing() {
        SlackMock mock = new SlackMock(new List<Integer>{ 200 });
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        System.enqueueJob(new ShipmentSlackAlertQueueable(new List<Id>(), 1));
        Test.stopTest();

        System.assertEquals(0, mock.callCount);
    }
}
