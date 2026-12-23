@IsTest
private class CleanChainScoringServiceTest {
    private static final String DEMO_REQUEST =
        '{"shipment_id":"TRUCK-4471","waste_type":"plastic",' +
        '"paperwork":{"delivered_claimed":true,"receipt_confirmed":false},' +
        '"declared_route":[{"lat":53.3498,"lon":-6.2603}],' +
        '"position_log":[{"timestamp":"2026-12-01T06:00:00Z","lat":53.3498,"lon":-6.2603}],' +
        '"satellite_change_scores":[{"site_id":"DEST","change_index":0.02},' +
        '{"site_id":"RURAL-01","change_index":0.78}]}';

    private static final String HIGH_RESPONSE =
        '{"shipment_id":"TRUCK-4471","score":87.7,"band":"High","findings":[' +
        '{"check":"unplanned_stop","value":1.0,"weight":0.25,"points":25.0,' +
        '"reason":"Unplanned stop of 3.5 h, 7.8 km from the declared route"},' +
        '{"check":"route_deviation","value":0.31,"weight":0.15,"points":4.7,' +
        '"reason":"Max distance from declared route: 7.8 km"},' +
        '{"check":"destination_no_change","value":0.93,"weight":0.3,"points":28.0,' +
        '"reason":"Declared destination change index 0.02 (expected >= 0.30 after a delivery)"},' +
        '{"check":"unlisted_site_change","value":1.0,"weight":0.3,"points":30.0,' +
        '"reason":"Unlisted site RURAL-01 next to the stop has change index 0.78 (new pile / track)"}' +
        '],"flags":[],"sha256":"33cdb01578659ad549885669be3ef2951f7a0c5debaf040266f7229411e7c6d5",' +
        '"scored_at":"2026-12-11T02:30:56.425288+00:00",' +
        '"evidence_key":"evidence/TRUCK-4471/2026-12-11T02:30:56.425288+00:00.json"}';

    private class LambdaMock implements HttpCalloutMock {
        private Integer statusCode;
        private String responseBody;
        private String expectedRequest;

        LambdaMock(Integer statusCode, String responseBody) {
            this(statusCode, responseBody, DEMO_REQUEST);
        }

        LambdaMock(Integer statusCode, String responseBody, String expectedRequest) {
            this.statusCode = statusCode;
            this.responseBody = responseBody;
            this.expectedRequest = expectedRequest;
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
            System.assertEquals(expectedRequest, request.getBody());

            HttpResponse response = new HttpResponse();
            response.setStatusCode(statusCode);
            response.setBody(responseBody);
            return response;
        }
    }

    @TestSetup
    static void createShipments() {
        insert new List<Shipment__c>{
            new Shipment__c(Shipment_Ref__c = 'TRUCK-4471'),
            new Shipment__c(Shipment_Ref__c = 'TRUCK-2208'),
            new Shipment__c(Shipment_Ref__c = 'TRUCK-REPLACE'),
            new Shipment__c()
        };
        Shipment__c replaceShipment = [
            SELECT Id
            FROM Shipment__c
            WHERE Shipment_Ref__c = 'TRUCK-REPLACE'
            LIMIT 1
        ];
        insert new Finding__c(
            Shipment__c = replaceShipment.Id,
            Check__c = 'no_arrival',
            Finding_Type__c = 'Paperwork',
            Points__c = 99,
            Reason__c = 'Stale finding to replace.'
        );
    }

    @IsTest
    static void savesScoreFindingsAndCreatesHighRiskCase() {
        Shipment__c shipment = [
            SELECT Id
            FROM Shipment__c
            WHERE Shipment_Ref__c = 'TRUCK-4471'
            LIMIT 1
        ];

        Test.setMock(HttpCalloutMock.class, new LambdaMock(200, HIGH_RESPONSE));
        Test.startTest();
        CleanChainScoringService.scoreShipment(shipment.Id, DEMO_REQUEST);
        Test.stopTest();

        Shipment__c scored = [
            SELECT Risk_Score__c, Risk_Band__c, Evidence_Hash__c,
                Evidence_Key__c, Last_Scored__c
            FROM Shipment__c
            WHERE Id = :shipment.Id
        ];
        System.assertEquals(87.7, scored.Risk_Score__c);
        System.assertEquals('High', scored.Risk_Band__c);
        System.assertEquals(
            '33cdb01578659ad549885669be3ef2951f7a0c5debaf040266f7229411e7c6d5',
            scored.Evidence_Hash__c
        );
        System.assertEquals(
            'evidence/TRUCK-4471/2026-12-11T02:30:56.425288+00:00.json',
            scored.Evidence_Key__c
        );
        System.assertNotEquals(null, scored.Last_Scored__c);

        List<Finding__c> findings = [
            SELECT Check__c, Finding_Type__c, Points__c
            FROM Finding__c
            WHERE Shipment__c = :shipment.Id
        ];
        System.assertEquals(4, findings.size(), 'Rescoring should replace the latest findings.');
        for (Finding__c finding : findings) {
            System.assertEquals('Satellite/Route', finding.Finding_Type__c);
        }

        update new Shipment__c(Id = shipment.Id, Risk_Score__c = 88.0);
        List<Case> cases = [
            SELECT Id, Status, Origin, Risk_Score__c, Evidence_Hash__c
            FROM Case
            WHERE Shipment__c = :shipment.Id
        ];
        System.assertEquals(1, cases.size(), 'An update while still High must not create another case.');
        System.assertEquals('New', cases[0].Status);
        System.assertEquals('Web', cases[0].Origin);
        System.assertEquals(87.7, cases[0].Risk_Score__c);
        System.assertEquals(scored.Evidence_Hash__c, cases[0].Evidence_Hash__c);
    }

    @IsTest
    static void savesPaperFindingsAlongsideSatelliteFindings() {
        Shipment__c shipment = [
            SELECT Id
            FROM Shipment__c
            WHERE Shipment_Ref__c = 'TRUCK-4471'
            LIMIT 1
        ];
        Test.setMock(
            HttpCalloutMock.class,
            new LambdaMock(200, responseWithPaperFindings())
        );

        Test.startTest();
        CleanChainScoringService.scoreShipment(shipment.Id, DEMO_REQUEST);
        Test.stopTest();

        List<Finding__c> findings = [
            SELECT Check__c, Finding_Type__c, Points__c, Reason__c, Value__c, Weight__c
            FROM Finding__c
            WHERE Shipment__c = :shipment.Id
        ];
        System.assertEquals(6, findings.size());

        Map<String, Finding__c> paperFindings = new Map<String, Finding__c>();
        Integer satelliteFindingCount = 0;
        for (Finding__c finding : findings) {
            if (finding.Finding_Type__c == 'Paperwork') {
                paperFindings.put(finding.Check__c, finding);
            } else {
                System.assertEquals('Satellite/Route', finding.Finding_Type__c);
                satelliteFindingCount++;
            }
        }

        System.assertEquals(4, satelliteFindingCount);
        System.assertEquals(2, paperFindings.size());
        System.assertEquals(8.0, paperFindings.get('no_arrival').Points__c);
        System.assertEquals(
            'No arrival receipt was found.',
            paperFindings.get('no_arrival').Reason__c
        );
        System.assertEquals(null, paperFindings.get('no_arrival').Value__c);
        System.assertEquals(null, paperFindings.get('no_arrival').Weight__c);
        System.assertEquals(12.5, paperFindings.get('receipt_mismatch').Points__c);
        System.assertEquals(
            'Receipt data does not match the shipment.',
            paperFindings.get('receipt_mismatch').Reason__c
        );
        System.assertEquals(null, paperFindings.get('receipt_mismatch').Value__c);
        System.assertEquals(null, paperFindings.get('receipt_mismatch').Weight__c);
    }

    @IsTest
    static void rescoringReplacesPaperAndSatelliteFindings() {
        Shipment__c shipment = [
            SELECT Id
            FROM Shipment__c
            WHERE Shipment_Ref__c = 'TRUCK-REPLACE'
            LIMIT 1
        ];
        String request = DEMO_REQUEST.replace('TRUCK-4471', 'TRUCK-REPLACE');
        String response = responseWithPaperFindings()
            .replace('TRUCK-4471', 'TRUCK-REPLACE');

        Test.setMock(
            HttpCalloutMock.class,
            new LambdaMock(200, response, request)
        );
        Test.startTest();
        CleanChainScoringService.scoreShipment(shipment.Id, request);
        Test.stopTest();

        List<Finding__c> findings = [
            SELECT Finding_Type__c, Check__c, Points__c, Reason__c
            FROM Finding__c
            WHERE Shipment__c = :shipment.Id
        ];
        System.assertEquals(6, findings.size());
        Integer replacementPaperFindingCount = 0;
        for (Finding__c finding : findings) {
            if (finding.Check__c == 'no_arrival') {
                System.assertEquals('Paperwork', finding.Finding_Type__c);
                System.assertEquals(8.0, finding.Points__c);
                System.assertEquals('No arrival receipt was found.', finding.Reason__c);
                replacementPaperFindingCount++;
            }
        }
        System.assertEquals(1, replacementPaperFindingCount);
    }

    @IsTest
    static void acceptsLambdaStatusAndBodyEnvelope() {
        Shipment__c shipment = [
            SELECT Id
            FROM Shipment__c
            WHERE Shipment_Ref__c = 'TRUCK-4471'
            LIMIT 1
        ];
        String wrappedResponse = JSON.serialize(new Map<String, Object>{
            'statusCode' => 200,
            'body' => HIGH_RESPONSE
        });
        Test.setMock(HttpCalloutMock.class, new LambdaMock(200, wrappedResponse));

        Test.startTest();
        CleanChainScoringService.scoreShipment(shipment.Id, DEMO_REQUEST);
        Test.stopTest();

        Shipment__c scored = [
            SELECT Risk_Score__c, Risk_Band__c
            FROM Shipment__c
            WHERE Id = :shipment.Id
        ];
        System.assertEquals(87.7, scored.Risk_Score__c);
        System.assertEquals('High', scored.Risk_Band__c);
    }

    @IsTest
    static void acceptsObjectEnvelopeAndMissingEvidenceKey() {
        Shipment__c shipment = [
            SELECT Id
            FROM Shipment__c
            WHERE Shipment_Ref__c = 'TRUCK-4471'
            LIMIT 1
        ];
        Map<String, Object> response = mutableHighResponse();
        response.remove('evidence_key');
        String wrappedResponse = JSON.serialize(new Map<String, Object>{
            'statusCode' => 200,
            'body' => response
        });
        Test.setMock(HttpCalloutMock.class, new LambdaMock(200, wrappedResponse));

        Test.startTest();
        CleanChainScoringService.scoreShipment(shipment.Id, DEMO_REQUEST);
        Test.stopTest();

        Shipment__c scored = [
            SELECT Evidence_Key__c
            FROM Shipment__c
            WHERE Id = :shipment.Id
        ];
        System.assertEquals(null, scored.Evidence_Key__c);
    }

    @IsTest
    static void acceptsMediumScoreAndNegativeTimezoneOffset() {
        Shipment__c shipment = [
            SELECT Id
            FROM Shipment__c
            WHERE Shipment_Ref__c = 'TRUCK-2208'
            LIMIT 1
        ];
        Map<String, Object> response = mutableHighResponse();
        response.put('score', 55.0);
        response.put('band', 'Medium');
        response.put('scored_at', '2026-12-11T02:30:56.425288-05:00');
        response.put('shipment_id', 'TRUCK-2208');
        String request = DEMO_REQUEST.replace('TRUCK-4471', 'TRUCK-2208');
        String responseBody = JSON.serialize(response);
        Test.setMock(HttpCalloutMock.class, new LambdaMock(200, responseBody, request));

        Test.startTest();
        CleanChainScoringService.scoreShipment(shipment.Id, request);
        Test.stopTest();

        Shipment__c scored = [
            SELECT Risk_Score__c, Risk_Band__c, Last_Scored__c
            FROM Shipment__c
            WHERE Id = :shipment.Id
        ];
        System.assertEquals(55.0, scored.Risk_Score__c);
        System.assertEquals('Medium', scored.Risk_Band__c);
        System.assertEquals(
            Datetime.newInstanceGmt(2026, 12, 11, 7, 30, 56),
            scored.Last_Scored__c
        );
    }

    @IsTest
    static void rejectsInvalidRequestsAndResponses() {
        Shipment__c shipment = [
            SELECT Id
            FROM Shipment__c
            WHERE Shipment_Ref__c = 'TRUCK-4471'
            LIMIT 1
        ];

        assertRequestFailure(null, DEMO_REQUEST);
        assertRequestFailure(shipment.Id, ' ');
        assertRequestFailure(shipment.Id, 'not json');
        assertRequestFailure(shipment.Id, '[]');
        assertRequestFailure(shipment.Id, '{}');

        Shipment__c missingReference = [
            SELECT Id
            FROM Shipment__c
            WHERE Shipment_Ref__c = null
            LIMIT 1
        ];
        assertRequestFailure(missingReference.Id, DEMO_REQUEST);

        Shipment__c deletedShipment = [
            SELECT Id
            FROM Shipment__c
            WHERE Shipment_Ref__c = 'TRUCK-2208'
            LIMIT 1
        ];
        delete deletedShipment;
        assertRequestFailure(deletedShipment.Id, DEMO_REQUEST.replace(
            'TRUCK-4471',
            'TRUCK-2208'
        ));

        String longValue = '';
        for (Integer indexValue = 0; indexValue < 1025; indexValue++) {
            longValue += 'x';
        }

        List<String> invalidResponses = new List<String>();
        Map<String, Object> response = mutableHighResponse();
        response.put('shipment_id', 'OTHER-SHIPMENT');
        invalidResponses.add(JSON.serialize(response));

        response = mutableHighResponse();
        response.put('score', 101);
        invalidResponses.add(JSON.serialize(response));

        response = mutableHighResponse();
        response.put('band', 'Low');
        invalidResponses.add(JSON.serialize(response));

        response = mutableHighResponse();
        response.put('sha256', 'not-a-hash');
        invalidResponses.add(JSON.serialize(response));

        response = mutableHighResponse();
        response.put('evidence_key', longValue);
        invalidResponses.add(JSON.serialize(response));

        invalidResponses.add(JSON.serialize(new Map<String, Object>{
            'statusCode' => 500,
            'body' => '{}'
        }));
        invalidResponses.add(JSON.serialize(new Map<String, Object>{
            'statusCode' => 200,
            'body' => 42
        }));
        invalidResponses.add('not json');
        invalidResponses.add('[]');

        response = mutableHighResponse();
        response.remove('shipment_id');
        invalidResponses.add(JSON.serialize(response));

        response = mutableHighResponse();
        response.remove('score');
        invalidResponses.add(JSON.serialize(response));

        response = mutableHighResponse();
        response.put('score', 'not numeric');
        invalidResponses.add(JSON.serialize(response));

        response = mutableHighResponse();
        response.put('scored_at', 'not a timestamp');
        invalidResponses.add(JSON.serialize(response));

        response = mutableHighResponse();
        response.put('evidence_key', 42);
        invalidResponses.add(JSON.serialize(response));

        response = mutableHighResponse();
        response.remove('findings');
        invalidResponses.add(JSON.serialize(response));

        response = mutableHighResponse();
        response.put('findings', new List<Object>{'not a finding'});
        invalidResponses.add(JSON.serialize(response));

        response = mutableHighResponse();
        List<Object> findings = (List<Object>) response.get('findings');
        Map<String, Object> secondFinding = (Map<String, Object>) findings[1];
        secondFinding.put('check', 'unplanned_stop');
        invalidResponses.add(JSON.serialize(response));

        response = mutableHighResponse();
        findings = (List<Object>) response.get('findings');
        Map<String, Object> firstFinding = (Map<String, Object>) findings[0];
        firstFinding.put('check', 'unsupported_check');
        invalidResponses.add(JSON.serialize(response));

        response = mutableHighResponse();
        findings = (List<Object>) response.get('findings');
        firstFinding = (Map<String, Object>) findings[0];
        firstFinding.put('value', 2);
        invalidResponses.add(JSON.serialize(response));

        response = mutableHighResponse();
        findings = (List<Object>) response.get('findings');
        firstFinding = (Map<String, Object>) findings[0];
        firstFinding.put('reason', longValue);
        invalidResponses.add(JSON.serialize(response));

        response = mutableHighResponse();
        response.put('paper_findings', 'not an array');
        invalidResponses.add(JSON.serialize(response));

        response = mutableHighResponse();
        response.put('paper_findings', new List<Object>{'not a finding'});
        invalidResponses.add(JSON.serialize(response));

        response = mutableHighResponse();
        response.put('paper_findings', new List<Object>{
            new Map<String, Object>{
                'check' => 'no_arrival',
                'points' => 8,
                'reason' => 'First reason'
            },
            new Map<String, Object>{
                'check' => 'no_arrival',
                'points' => 8,
                'reason' => 'Duplicate reason'
            }
        });
        invalidResponses.add(JSON.serialize(response));

        response = mutableHighResponse();
        response.put('paper_findings', new List<Object>{
            new Map<String, Object>{
                'check' => 'no_arrival',
                'points' => 101,
                'reason' => 'Out of range'
            }
        });
        invalidResponses.add(JSON.serialize(response));

        response = mutableHighResponse();
        response.put('paper_findings', new List<Object>{
            new Map<String, Object>{
                'check' => 'no_arrival',
                'points' => 8,
                'reason' => longValue
            }
        });
        invalidResponses.add(JSON.serialize(response));

        Test.setMock(HttpCalloutMock.class, new ResponseSequenceMock(invalidResponses));
        Test.startTest();
        Integer responseIndex = 0;
        for (String invalidResponse : invalidResponses) {
            Boolean failed = false;
            try {
                CleanChainScoringService.scoreShipment(shipment.Id, DEMO_REQUEST);
            } catch (CleanChainScoringService.ScoringException error) {
                failed = true;
            }
            System.assert(failed, 'Expected response validation failure at index ' + responseIndex);
            responseIndex++;
        }
        Test.stopTest();
    }

    @IsTest
    static void rejectsPayloadForDifferentShipment() {
        Shipment__c shipment = [
            SELECT Id
            FROM Shipment__c
            WHERE Shipment_Ref__c = 'TRUCK-2208'
            LIMIT 1
        ];

        try {
            CleanChainScoringService.scoreShipment(shipment.Id, DEMO_REQUEST);
            System.assert(false, 'Expected a shipment reference validation error.');
        } catch (CleanChainScoringService.ScoringException error) {
            System.assert(error.getMessage().contains('must match Shipment_Ref__c'));
        }
    }

    @IsTest
    static void doesNotUpdateShipmentWhenLambdaReturnsError() {
        Shipment__c shipment = [
            SELECT Id
            FROM Shipment__c
            WHERE Shipment_Ref__c = 'TRUCK-4471'
            LIMIT 1
        ];

        Test.setMock(HttpCalloutMock.class, new LambdaMock(503, 'service unavailable'));
        Test.startTest();
        try {
            CleanChainScoringService.scoreShipment(shipment.Id, DEMO_REQUEST);
            System.assert(false, 'Expected an HTTP error.');
        } catch (CleanChainScoringService.ScoringException error) {
            System.assert(error.getMessage().contains('HTTP 503'));
        }
        Test.stopTest();

        Shipment__c unchanged = [
            SELECT Risk_Score__c, Risk_Band__c, Evidence_Hash__c
            FROM Shipment__c
            WHERE Id = :shipment.Id
        ];
        System.assertEquals(null, unchanged.Risk_Score__c);
        System.assertEquals(null, unchanged.Risk_Band__c);
        System.assertEquals(null, unchanged.Evidence_Hash__c);
    }

    @IsTest
    static void doesNotCreateDuplicateWhenOpenCaseAlreadyExists() {
        Shipment__c shipment = [
            SELECT Id
            FROM Shipment__c
            WHERE Shipment_Ref__c = 'TRUCK-2208'
            LIMIT 1
        ];
        insert new Case(
            Subject = 'Existing open risk case',
            Status = 'New',
            Origin = 'Web',
            Shipment__c = shipment.Id
        );

        String request = DEMO_REQUEST.replace('TRUCK-4471', 'TRUCK-2208');
        String response = HIGH_RESPONSE.replace('TRUCK-4471', 'TRUCK-2208');
        Test.setMock(HttpCalloutMock.class, new LambdaMock(200, response, request));

        Test.startTest();
        CleanChainScoringService.scoreShipment(shipment.Id, request);
        Test.stopTest();

        System.assertEquals(1, [
            SELECT COUNT()
            FROM Case
            WHERE Shipment__c = :shipment.Id
                AND IsClosed = false
        ]);
    }

    private static String responseWithPaperFindings() {
        return HIGH_RESPONSE.substring(0, HIGH_RESPONSE.length() - 1) +
            ',"paper_findings":[' +
            '{"check":"no_arrival","points":8.0,"reason":"No arrival receipt was found."},' +
            '{"check":"receipt_mismatch","points":12.5,' +
            '"reason":"Receipt data does not match the shipment."}' +
            ']}';
    }

    private static Map<String, Object> mutableHighResponse() {
        return (Map<String, Object>) JSON.deserializeUntyped(HIGH_RESPONSE);
    }

    private static void assertRequestFailure(Id shipmentId, String requestJson) {
        Boolean failed = false;
        try {
            CleanChainScoringService.scoreShipment(shipmentId, requestJson);
        } catch (CleanChainScoringService.ScoringException error) {
            failed = true;
        }
        System.assert(failed, 'Expected request validation failure.');
    }

    private class ResponseSequenceMock implements HttpCalloutMock {
        private List<String> responseBodies;
        private Integer responseIndex = 0;

        ResponseSequenceMock(List<String> responseBodies) {
            this.responseBodies = responseBodies;
        }

        public HttpResponse respond(HttpRequest request) {
            HttpResponse response = new HttpResponse();
            response.setStatusCode(200);
            response.setBody(responseBodies[responseIndex]);
            responseIndex++;
            return response;
        }
    }
}
