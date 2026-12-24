@IsTest
private class ExplainShipmentRiskActionTest {
    private static final String SHIPMENT_WITH_FINDINGS = 'INSPECTOR-HIGH';
    private static final String SHIPMENT_WITHOUT_FINDINGS = 'INSPECTOR-NONE';

    @TestSetup
    static void createTestData() {
        ShipmentScoringTriggerHandler.suppressAutomation = true;
        try {
            insert new List<Shipment__c>{
                new Shipment__c(
                    Shipment_Ref__c = SHIPMENT_WITH_FINDINGS,
                    Risk_Score__c = 87.7,
                    Risk_Band__c = 'Medium',
                    Evidence_Hash__c = 'a'.repeat(64)
                ),
                new Shipment__c(
                    Shipment_Ref__c = SHIPMENT_WITHOUT_FINDINGS,
                    Risk_Score__c = 12.5,
                    Risk_Band__c = 'Low',
                    Evidence_Hash__c = 'b'.repeat(64)
                )
            };
        } finally {
            ShipmentScoringTriggerHandler.suppressAutomation = false;
        }

        Shipment__c shipment = [
            SELECT Id
            FROM Shipment__c
            WHERE Shipment_Ref__c = :SHIPMENT_WITH_FINDINGS
            LIMIT 1
        ];
        insert new List<Finding__c>{
            new Finding__c(
                Shipment__c = shipment.Id,
                Check__c = 'Unplanned Stop',
                Finding_Type__c = 'Paperwork',
                Points__c = 4.7,
                Reason__c = 'Lower point finding.'
            ),
            new Finding__c(
                Shipment__c = shipment.Id,
                Check__c = 'Route Deviation',
                Finding_Type__c = 'Paperwork',
                Points__c = 30,
                Reason__c = 'Highest point finding.'
            ),
            new Finding__c(
                Shipment__c = shipment.Id,
                Check__c = 'Destination No Change',
                Finding_Type__c = 'Paperwork',
                Points__c = 25,
                Reason__c = 'Middle point finding.'
            ),
            new Finding__c(
                Shipment__c = shipment.Id,
                Check__c = 'Unlisted Site Change',
                Finding_Type__c = 'Paperwork',
                Points__c = 12,
                Reason__c = 'Fourth point finding.'
            )
        };
    }

    @IsTest
    static void explainsFoundShipmentWithTopThreeFindingsInPointOrder() {
        ExplainShipmentRiskAction.Request request =
            new ExplainShipmentRiskAction.Request();
        request.shipmentRef = '  ' + SHIPMENT_WITH_FINDINGS.toLowerCase() + '  ';

        Test.startTest();
        List<ExplainShipmentRiskAction.Response> results =
            ExplainShipmentRiskAction.explain(
                new List<ExplainShipmentRiskAction.Request>{ request }
            );
        Test.stopTest();

        System.assertEquals(1, results.size());
        ExplainShipmentRiskAction.Response result = results[0];
        System.assertEquals(87.7, result.score);
        System.assertEquals('Medium', result.band);
        System.assertEquals('a'.repeat(64), result.evidenceHash);
        System.assertEquals(3, result.topFindings.size());
        System.assert(result.topFindings[0].contains('Route Deviation'));
        System.assert(result.topFindings[0].contains('30'));
        System.assert(result.topFindings[1].contains('Destination No Change'));
        System.assert(result.topFindings[1].contains('25'));
        System.assert(result.topFindings[2].contains('Unlisted Site Change'));
        System.assert(result.topFindings[2].contains('12'));
        System.assert(result.message.contains('simulated data'));
    }

    @IsTest
    static void returnsClearMessageWhenShipmentIsNotFound() {
        ExplainShipmentRiskAction.Request request =
            new ExplainShipmentRiskAction.Request();
        request.shipmentRef = 'INSPECTOR-MISSING';

        List<ExplainShipmentRiskAction.Response> results =
            ExplainShipmentRiskAction.explain(
                new List<ExplainShipmentRiskAction.Request>{ request }
            );

        System.assertEquals(1, results.size());
        System.assert(
            results[0].message.contains('No shipment was found'),
            results[0].message
        );
        System.assertEquals(null, results[0].score);
        System.assertEquals(null, results[0].band);
    }

    @IsTest
    static void returnsClearMessageWhenShipmentHasNoFindings() {
        ExplainShipmentRiskAction.Request request =
            new ExplainShipmentRiskAction.Request();
        request.shipmentRef = SHIPMENT_WITHOUT_FINDINGS;

        List<ExplainShipmentRiskAction.Response> results =
            ExplainShipmentRiskAction.explain(
                new List<ExplainShipmentRiskAction.Request>{ request }
            );

        System.assertEquals(1, results.size());
        System.assertEquals(12.5, results[0].score);
        System.assertEquals('Low', results[0].band);
        System.assertEquals(0, results[0].topFindings.size());
        System.assert(results[0].message.contains('simulated data'));
        System.assert(results[0].message.contains('No findings are recorded'));
    }
}
