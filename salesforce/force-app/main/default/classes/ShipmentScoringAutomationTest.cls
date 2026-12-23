@IsTest
private class ShipmentScoringAutomationTest {
    private static final String EVIDENCE_HASH =
        'dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd';

    private class ScoringMock implements HttpCalloutMock {
        private Integer statusCode;
        private Boolean lowRisk;

        ScoringMock(Integer statusCode, Boolean lowRisk) {
            this.statusCode = statusCode;
            this.lowRisk = lowRisk;
        }

        public HttpResponse respond(HttpRequest request) {
            if (request.getEndpoint() == 'callout:Clean_Chain_Slack') {
                HttpResponse slackResponse = new HttpResponse();
                slackResponse.setStatusCode(200);
                slackResponse.setBody('ok');
                return slackResponse;
            }
            System.assertEquals('callout:CleanChain_Lambda', request.getEndpoint());
            System.assertEquals('POST', request.getMethod());
            System.assertEquals('application/json', request.getHeader('Content-Type'));

            HttpResponse response = new HttpResponse();
            response.setStatusCode(statusCode);
            if (statusCode != 200) {
                response.setBody('{"error":"scoring unavailable"}');
                return response;
            }

            Map<String, Object> input =
                (Map<String, Object>) JSON.deserializeUntyped(request.getBody());
            String shipmentId = (String) input.get('shipment_id');
            List<Object> findings = new List<Object>();
            Decimal score = lowRisk ? 10 : 87.7;
            String band = lowRisk ? 'Low' : 'High';

            if (!lowRisk) {
                findings.add(new Map<String, Object>{
                    'check' => 'unplanned_stop',
                    'value' => 1.0,
                    'weight' => 0.25,
                    'points' => 25.0,
                    'reason' => 'Unplanned stop in test response'
                });
            }

            response.setBody(JSON.serialize(new Map<String, Object>{
                'shipment_id' => shipmentId,
                'score' => score,
                'band' => band,
                'findings' => findings,
                'sha256' => EVIDENCE_HASH,
                'scored_at' => '2026-12-11T00:00:00Z',
                'evidence_key' => 'evidence/' + shipmentId + '/test.json'
            }));
            return response;
        }
    }

    private class DeliberateQueueableFailureException extends Exception {}

    private class UnexpectedFailureQueueable implements Queueable {
        private Id shipmentId;

        UnexpectedFailureQueueable(Id shipmentId) {
            this.shipmentId = shipmentId;
        }

        public void execute(QueueableContext context) {
            System.attachFinalizer(new ShipmentScoringFinalizer(shipmentId));
            throw new DeliberateQueueableFailureException(
                'test-only queueable exception'
            );
        }
    }

    private static String requestFor(String shipmentRef) {
        return JSON.serialize(new Map<String, Object>{
            'demo' => 'truck_4471',
            'shipment_id' => shipmentRef
        });
    }

    private static Shipment__c createReadyShipment(String shipmentRef) {
        Shipment__c shipment = new Shipment__c(
            Shipment_Ref__c = shipmentRef,
            Scoring_Status__c = 'Scoring'
        );
        Boolean wasSuppressed = ShipmentScoringTriggerHandler.suppressAutomation;
        ShipmentScoringTriggerHandler.suppressAutomation = true;
        try {
            insert shipment;
        } finally {
            ShipmentScoringTriggerHandler.suppressAutomation = wasSuppressed;
        }
        update new Shipment__c(
            Id = shipment.Id,
            Scoring_Input_Json__c = requestFor(shipmentRef)
        );
        return shipment;
    }

    @IsTest
    static void successfulCalloutAndFinalizerSuccessPathMarksScored() {
        Shipment__c shipment = createReadyShipment('QUEUE-SUCCESS');
        Test.setMock(HttpCalloutMock.class, new ScoringMock(200, false));

        Test.startTest();
        System.enqueueJob(new ShipmentScoringCalloutQueueable(shipment.Id, false));
        Test.stopTest();

        Shipment__c scored = [
            SELECT Risk_Score__c, Risk_Band__c, Evidence_Hash__c,
                Evidence_Key__c, Scoring_Status__c, Scoring_Error__c
            FROM Shipment__c
            WHERE Id = :shipment.Id
        ];
        System.assertEquals(87.7, scored.Risk_Score__c);
        System.assertEquals('High', scored.Risk_Band__c);
        System.assertEquals(EVIDENCE_HASH, scored.Evidence_Hash__c);
        System.assertEquals('evidence/QUEUE-SUCCESS/test.json', scored.Evidence_Key__c);
        System.assertEquals('Scored', scored.Scoring_Status__c);
        System.assertEquals(null, scored.Scoring_Error__c);
        System.assertEquals(1, [
            SELECT COUNT()
            FROM Finding__c
            WHERE Shipment__c = :shipment.Id
        ]);
    }

    @IsTest
    static void failedCalloutRecordsFailureAndRetryPolicyAllowsThreeRetries() {
        Shipment__c shipment = createReadyShipment('QUEUE-FAILURE');
        Test.setMock(HttpCalloutMock.class, new ScoringMock(503, false));

        Test.startTest();
        System.enqueueJob(new ShipmentScoringCalloutQueueable(shipment.Id, false));
        Test.stopTest();

        Shipment__c failed = [
            SELECT Scoring_Status__c, Scoring_Error__c, Scoring_Attempts__c
            FROM Shipment__c
            WHERE Id = :shipment.Id
        ];
        System.assertEquals('Failed', failed.Scoring_Status__c);
        System.assert(failed.Scoring_Error__c.contains('HTTP 503'));
        System.assert(failed.Scoring_Attempts__c >= 1);
        System.assert(failed.Scoring_Attempts__c <= 4);
        System.assert(ShipmentScoringFinalizer.shouldRetry(1));
        System.assert(ShipmentScoringFinalizer.shouldRetry(3));
        System.assertEquals(false, ShipmentScoringFinalizer.shouldRetry(4));
    }

    @IsTest
    static void retryQueueableCanScorePreviouslyFailedShipment() {
        Shipment__c shipment = createReadyShipment('QUEUE-RETRY');
        ShipmentScoringTriggerHandler.updateInternally(new Shipment__c(
            Id = shipment.Id,
            Scoring_Status__c = 'Failed',
            Scoring_Attempts__c = 1,
            Scoring_Error__c = 'Temporary callout failure'
        ));
        Test.setMock(HttpCalloutMock.class, new ScoringMock(200, true));

        Test.startTest();
        System.enqueueJob(new ShipmentScoringCalloutQueueable(shipment.Id, true));
        Test.stopTest();

        Shipment__c retried = [
            SELECT Risk_Score__c, Scoring_Status__c, Scoring_Error__c,
                Scoring_Attempts__c
            FROM Shipment__c
            WHERE Id = :shipment.Id
        ];
        System.assertEquals(10, retried.Risk_Score__c);
        System.assertEquals('Scored', retried.Scoring_Status__c);
        System.assertEquals(null, retried.Scoring_Error__c);
        System.assertEquals(1, retried.Scoring_Attempts__c);
    }

    @IsTest
    static void exhaustedRetryRecordsFinalErrorWithoutSchedulingAnotherRetry() {
        Shipment__c shipment = createReadyShipment('QUEUE-FINAL-FAILURE');
        ShipmentScoringTriggerHandler.updateInternally(new Shipment__c(
            Id = shipment.Id,
            Scoring_Status__c = 'Failed',
            Scoring_Attempts__c = 3
        ));

        Test.startTest();
        ShipmentScoringFinalizer.recordFailure(
            shipment.Id,
            'Final scoring attempt failed'
        );
        System.assertEquals(0, Limits.getQueueableJobs());
        Test.stopTest();

        Shipment__c failed = [
            SELECT Scoring_Status__c, Scoring_Error__c, Scoring_Attempts__c
            FROM Shipment__c
            WHERE Id = :shipment.Id
        ];
        System.assertEquals('Failed', failed.Scoring_Status__c);
        System.assertEquals('Final scoring attempt failed', failed.Scoring_Error__c);
        System.assertEquals(4, failed.Scoring_Attempts__c);
    }

    @IsTest
    static void finalizerRecordsUnexpectedQueueableFailure() {
        Shipment__c shipment = createReadyShipment('QUEUE-FINALIZER-FAILURE');
        ShipmentScoringTriggerHandler.updateInternally(new Shipment__c(
            Id = shipment.Id,
            Scoring_Attempts__c = 3
        ));

        Test.startTest();
        System.enqueueJob(new UnexpectedFailureQueueable(shipment.Id));
        try {
            Test.stopTest();
        } catch (DeliberateQueueableFailureException expected) {
            System.assertEquals(
                'test-only queueable exception',
                expected.getMessage()
            );
        }

        Shipment__c failed = [
            SELECT Scoring_Status__c, Scoring_Error__c, Scoring_Attempts__c
            FROM Shipment__c
            WHERE Id = :shipment.Id
        ];
        System.assertEquals('Failed', failed.Scoring_Status__c);
        System.assert(failed.Scoring_Error__c.contains('test-only queueable exception'));
        System.assertEquals(4, failed.Scoring_Attempts__c);
    }

    @IsTest
    static void pendingTransitionEnqueuesSingleCalloutJob() {
        Shipment__c shipment = new Shipment__c(Shipment_Ref__c = 'QUEUE-PENDING');
        insert shipment;
        Test.setMock(HttpCalloutMock.class, new ScoringMock(200, true));

        update new Shipment__c(
            Id = shipment.Id,
            Scoring_Input_Json__c = requestFor('QUEUE-PENDING'),
            Scoring_Status__c = 'Pending'
        );
        System.assertEquals(1, Limits.getQueueableJobs());
    }

    @IsTest
    static void calloutQueueableMarksMissingInputAsFailed() {
        Shipment__c shipment = new Shipment__c(
            Shipment_Ref__c = 'QUEUE-NO-INPUT',
            Scoring_Status__c = 'Scoring'
        );
        insert shipment;

        Test.startTest();
        System.enqueueJob(new ShipmentScoringCalloutQueueable(shipment.Id, false));
        Test.stopTest();

        Shipment__c failed = [
            SELECT Scoring_Status__c, Scoring_Error__c, Scoring_Attempts__c
            FROM Shipment__c
            WHERE Id = :shipment.Id
        ];
        System.assertEquals('Failed', failed.Scoring_Status__c);
        System.assert(failed.Scoring_Error__c.contains('Scoring_Input_Json__c'));
        System.assertEquals(1, failed.Scoring_Attempts__c);
    }

    @IsTest
    static void insertedShipmentWithoutInputIsQueuedAndMarkedFailed() {
        Test.startTest();
        Shipment__c shipment = new Shipment__c(Shipment_Ref__c = 'QUEUE-INSERT-NO-INPUT');
        insert shipment;
        System.assertEquals(1, Limits.getQueueableJobs());
        Test.stopTest();

        Shipment__c failed = [
            SELECT Scoring_Status__c, Scoring_Error__c, Scoring_Attempts__c
            FROM Shipment__c
            WHERE Id = :shipment.Id
        ];
        System.assertEquals('Failed', failed.Scoring_Status__c);
        System.assert(failed.Scoring_Error__c.contains('Scoring_Input_Json__c'));
        System.assertEquals(1, failed.Scoring_Attempts__c);
    }

    @IsTest
    static void bulkInsertEnqueuesOneJobForEachOfFiftyShipments() {
        List<Shipment__c> shipments = new List<Shipment__c>();
        for (Integer indexValue = 0; indexValue < 50; indexValue++) {
            String shipmentRef = 'QUEUE-BULK-' + indexValue;
            shipments.add(new Shipment__c(
                Shipment_Ref__c = shipmentRef,
                Scoring_Input_Json__c = requestFor(shipmentRef)
            ));
        }
        Test.setMock(HttpCalloutMock.class, new ScoringMock(200, true));

        insert shipments;
        System.assertEquals(50, Limits.getQueueableJobs());
    }
}
