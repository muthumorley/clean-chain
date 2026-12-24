public with sharing class ExplainShipmentRiskAction {
    public class Request {
        @InvocableVariable(
            label='Shipment Reference'
            description='The Shipment_Ref__c value to explain.'
            required=true
        )
        public String shipmentRef;
    }

    public class Response {
        @InvocableVariable(label='Risk Score')
        public Decimal score;

        @InvocableVariable(label='Risk Band')
        public String band;

        @InvocableVariable(
            label='Top Findings'
            description='Findings ordered by points, each with check, points, and reason.'
        )
        public List<String> topFindings = new List<String>();

        @InvocableVariable(label='Evidence Hash')
        public String evidenceHash;

        @InvocableVariable(label='Message')
        public String message;
    }

    @InvocableMethod(
        label='Explain shipment risk'
        description='Read-only explanation of a shipment risk score using simulated data.'
    )
    public static List<Response> explain(List<Request> requests) {
        List<Response> responses = new List<Response>();
        Set<String> shipmentRefs = new Set<String>();

        for (Request request : requests) {
            if (request != null && !String.isBlank(request.shipmentRef)) {
                shipmentRefs.add(request.shipmentRef.trim());
            }
        }

        Map<String, Shipment__c> shipmentsByRef = new Map<String, Shipment__c>();
        if (!shipmentRefs.isEmpty()) {
            for (Shipment__c shipment : [
                SELECT Id, Shipment_Ref__c, Risk_Score__c, Risk_Band__c,
                    Evidence_Hash__c
                FROM Shipment__c
                WHERE Shipment_Ref__c IN :shipmentRefs
                WITH USER_MODE
            ]) {
                shipmentsByRef.put(shipment.Shipment_Ref__c.toLowerCase(), shipment);
            }
        }

        Map<Id, List<String>> findingsByShipmentId = new Map<Id, List<String>>();
        if (!shipmentsByRef.isEmpty()) {
            Set<Id> shipmentIds = new Set<Id>();
            for (Shipment__c shipment : shipmentsByRef.values()) {
                shipmentIds.add(shipment.Id);
                findingsByShipmentId.put(shipment.Id, new List<String>());
            }

            for (Finding__c finding : [
                SELECT Shipment__c, Check__c, Points__c, Reason__c
                FROM Finding__c
                WHERE Shipment__c IN :shipmentIds
                WITH USER_MODE
                ORDER BY Points__c DESC, Id ASC
            ]) {
                List<String> topFindings =
                    findingsByShipmentId.get(finding.Shipment__c);
                if (topFindings.size() < 3) {
                    topFindings.add(
                        'Check: ' + String.valueOf(finding.Check__c) +
                        '; Points: ' + String.valueOf(finding.Points__c) +
                        '; Reason: ' + String.valueOf(finding.Reason__c)
                    );
                }
            }
        }

        for (Request request : requests) {
            Response response = new Response();
            if (request == null || String.isBlank(request.shipmentRef)) {
                response.message = 'Enter a shipment reference.';
                responses.add(response);
                continue;
            }

            String shipmentRef = request.shipmentRef.trim();
            Shipment__c shipment = shipmentsByRef.get(shipmentRef.toLowerCase());
            if (shipment == null) {
                response.message =
                    'No shipment was found for reference: ' + shipmentRef + '.';
                responses.add(response);
                continue;
            }

            response.score = shipment.Risk_Score__c;
            response.band = shipment.Risk_Band__c;
            response.evidenceHash = shipment.Evidence_Hash__c;
            response.topFindings = findingsByShipmentId.get(shipment.Id);
            response.message = 'This explanation is based on simulated data.';
            if (response.score == null) {
                response.message += ' No risk score is currently recorded.';
            }
            if (response.topFindings.isEmpty()) {
                response.message += ' No findings are recorded for this shipment.';
            }
            responses.add(response);
        }

        return responses;
    }
}
