public with sharing class CleanChainScoringService {
    public class ScoringException extends Exception {}

    public static void scoreShipment(Id shipmentRecordId, String requestJson) {
        if (shipmentRecordId == null) {
            throw new ScoringException('A Shipment record ID is required.');
        }
        if (String.isBlank(requestJson)) {
            throw new ScoringException('The scoring request JSON is required.');
        }

        Map<String, Object> requestPayload = deserializeObject(requestJson, 'request');
        String requestShipmentId = requiredString(requestPayload, 'shipment_id', 'request');
        List<Shipment__c> shipments = [
            SELECT Id, Shipment_Ref__c
            FROM Shipment__c
            WHERE Id = :shipmentRecordId
            LIMIT 1
        ];
        if (shipments.isEmpty()) {
            throw new ScoringException('The Shipment record was not found.');
        }

        Shipment__c shipment = shipments[0];
        if (String.isBlank(shipment.Shipment_Ref__c) ||
            !shipment.Shipment_Ref__c.equalsIgnoreCase(requestShipmentId)) {
            throw new ScoringException(
                'The request shipment_id must match Shipment_Ref__c on the Salesforce record.'
            );
        }

        HttpRequest request = new HttpRequest();
        request.setEndpoint('callout:CleanChain_Lambda');
        request.setMethod('POST');
        request.setHeader('Content-Type', 'application/json');
        request.setHeader('Accept', 'application/json');
        request.setTimeout(120000);
        request.setBody(requestJson);

        HttpResponse httpResponse = new Http().send(request);
        if (httpResponse.getStatusCode() != 200) {
            throw new ScoringException(
                'Lambda returned HTTP ' + httpResponse.getStatusCode() + ': ' +
                httpResponse.getBody()
            );
        }

        Map<String, Object> responsePayload = parseResponse(httpResponse.getBody());
        String responseShipmentId = requiredString(responsePayload, 'shipment_id', 'response');
        if (!shipment.Shipment_Ref__c.equalsIgnoreCase(responseShipmentId)) {
            throw new ScoringException('Lambda returned a different shipment_id.');
        }

        Decimal score = requiredDecimal(responsePayload, 'score', 'response');
        if (score < 0 || score > 100) {
            throw new ScoringException('Lambda returned a score outside the 0 to 100 range.');
        }
        score = score.setScale(1, RoundingMode.HALF_UP);

        String band = requiredString(responsePayload, 'band', 'response');
        if (band != expectedBand(score)) {
            throw new ScoringException('Lambda returned a risk band inconsistent with its score.');
        }

        String evidenceHash = requiredString(responsePayload, 'sha256', 'response');
        if (!Pattern.compile('(?i)^[0-9a-f]{64}$').matcher(evidenceHash).matches()) {
            throw new ScoringException('Lambda returned an invalid SHA-256 hash.');
        }

        Datetime scoredAt = parseScoredAt(requiredString(responsePayload, 'scored_at', 'response'));
        String evidenceKey = optionalString(responsePayload, 'evidence_key');
        if (evidenceKey != null && evidenceKey.length() > 1024) {
            throw new ScoringException('Lambda returned an evidence key longer than 1024 characters.');
        }

        List<Finding__c> findings = parseFindings(responsePayload, shipment.Id);
        appendPaperFindings(responsePayload, shipment.Id, findings);

        delete [
            SELECT Id
            FROM Finding__c
            WHERE Shipment__c = :shipment.Id
        ];

        shipment.Risk_Score__c = score;
        shipment.Risk_Band__c = band;
        shipment.Evidence_Hash__c = evidenceHash.toLowerCase();
        shipment.Evidence_Key__c = evidenceKey;
        shipment.Last_Scored__c = scoredAt;
        update shipment;

        if (!findings.isEmpty()) {
            insert findings;
        }
    }

    private static Map<String, Object> parseResponse(String responseBody) {
        Map<String, Object> payload = deserializeObject(responseBody, 'response');
        if (payload.containsKey('statusCode') && payload.containsKey('body')) {
            Decimal statusCode = requiredDecimal(payload, 'statusCode', 'response wrapper');
            if (statusCode != 200) {
                throw new ScoringException('Lambda response wrapper reported HTTP ' + statusCode + '.');
            }

            Object wrappedBody = payload.get('body');
            if (wrappedBody instanceof String) {
                return deserializeObject((String) wrappedBody, 'response body');
            }
            if (wrappedBody instanceof Map<String, Object>) {
                return (Map<String, Object>) wrappedBody;
            }
            throw new ScoringException('Lambda response wrapper body must be a JSON object or string.');
        }
        return payload;
    }

    private static Map<String, Object> deserializeObject(String jsonText, String label) {
        Object decoded;
        try {
            decoded = JSON.deserializeUntyped(jsonText);
        } catch (JSONException error) {
            throw new ScoringException('Lambda ' + label + ' is not valid JSON.');
        }
        if (!(decoded instanceof Map<String, Object>)) {
            throw new ScoringException('Lambda ' + label + ' must be a JSON object.');
        }
        return (Map<String, Object>) decoded;
    }

    private static List<Finding__c> parseFindings(
        Map<String, Object> responsePayload,
        Id shipmentId
    ) {
        Object rawFindings = responsePayload.get('findings');
        if (!(rawFindings instanceof List<Object>)) {
            throw new ScoringException('Lambda response must include a findings array.');
        }

        List<Finding__c> findings = new List<Finding__c>();
        Set<String> seenChecks = new Set<String>();
        for (Object rawFinding : (List<Object>) rawFindings) {
            if (!(rawFinding instanceof Map<String, Object>)) {
                throw new ScoringException('Each Lambda finding must be a JSON object.');
            }
            Map<String, Object> finding = (Map<String, Object>) rawFinding;
            String check = requiredString(finding, 'check', 'finding');
            if (seenChecks.contains(check)) {
                throw new ScoringException('Lambda returned a duplicate finding check: ' + check);
            }
            seenChecks.add(check);

            String checkLabel = findingLabel(check);
            Decimal value = requiredDecimal(finding, 'value', 'finding');
            Decimal weight = requiredDecimal(finding, 'weight', 'finding');
            Decimal points = requiredDecimal(finding, 'points', 'finding');
            String reason = requiredString(finding, 'reason', 'finding');
            if (value < 0 || value > 1 || weight < 0 || weight > 1 || points < 0 || points > 100) {
                throw new ScoringException('Lambda returned out-of-range finding values.');
            }
            if (reason.length() > 255) {
                throw new ScoringException('A finding reason exceeds the Salesforce 255-character field limit.');
            }

            findings.add(new Finding__c(
                Shipment__c = shipmentId,
                Check__c = checkLabel,
                Finding_Type__c = 'Satellite/Route',
                Value__c = value.setScale(2, RoundingMode.HALF_UP),
                Weight__c = weight.setScale(2, RoundingMode.HALF_UP),
                Points__c = points.setScale(1, RoundingMode.HALF_UP),
                Reason__c = reason
            ));
        }
        return findings;
    }

    private static void appendPaperFindings(
        Map<String, Object> responsePayload,
        Id shipmentId,
        List<Finding__c> findings
    ) {
        Object rawFindings = responsePayload.get('paper_findings');
        if (rawFindings == null) {
            return;
        }
        if (!(rawFindings instanceof List<Object>)) {
            throw new ScoringException('Lambda paper_findings must be an array.');
        }

        Set<String> seenChecks = new Set<String>();
        for (Object rawFinding : (List<Object>) rawFindings) {
            if (!(rawFinding instanceof Map<String, Object>)) {
                throw new ScoringException('Each Lambda paper finding must be a JSON object.');
            }
            Map<String, Object> finding = (Map<String, Object>) rawFinding;
            String check = requiredString(finding, 'check', 'paper finding');
            if (seenChecks.contains(check)) {
                throw new ScoringException(
                    'Lambda returned a duplicate paper finding check: ' + check
                );
            }
            seenChecks.add(check);

            Decimal points = requiredDecimal(finding, 'points', 'paper finding');
            if (points < 0 || points > 100) {
                throw new ScoringException('Lambda returned out-of-range paper finding points.');
            }
            String reason = requiredString(finding, 'reason', 'paper finding');
            if (reason.length() > 255) {
                throw new ScoringException(
                    'A paper finding reason exceeds the Salesforce 255-character field limit.'
                );
            }

            findings.add(new Finding__c(
                Shipment__c = shipmentId,
                Check__c = check,
                Finding_Type__c = 'Paperwork',
                Points__c = points.setScale(1, RoundingMode.HALF_UP),
                Reason__c = reason
            ));
        }
    }

    private static String findingLabel(String check) {
        if (check == 'unplanned_stop') {
            return 'Unplanned Stop';
        }
        if (check == 'route_deviation') {
            return 'Route Deviation';
        }
        if (check == 'destination_no_change') {
            return 'Destination No Change';
        }
        if (check == 'unlisted_site_change') {
            return 'Unlisted Site Change';
        }
        throw new ScoringException('Lambda returned an unsupported finding check: ' + check);
    }

    private static String expectedBand(Decimal score) {
        if (score >= 70) {
            return 'High';
        }
        if (score >= 40) {
            return 'Medium';
        }
        return 'Low';
    }

    private static String requiredString(Map<String, Object> payload, String key, String label) {
        Object value = payload.get(key);
        if (!(value instanceof String) || String.isBlank((String) value)) {
            throw new ScoringException('Lambda ' + label + ' is missing string field "' + key + '".');
        }
        return (String) value;
    }

    private static String optionalString(Map<String, Object> payload, String key) {
        Object value = payload.get(key);
        if (value == null) {
            return null;
        }
        if (!(value instanceof String)) {
            throw new ScoringException('Lambda response field "' + key + '" must be a string.');
        }
        return (String) value;
    }

    private static Decimal requiredDecimal(Map<String, Object> payload, String key, String label) {
        Object value = payload.get(key);
        if (value == null) {
            throw new ScoringException('Lambda ' + label + ' is missing numeric field "' + key + '".');
        }
        try {
            return Decimal.valueOf(String.valueOf(value));
        } catch (TypeException error) {
            throw new ScoringException('Lambda ' + label + ' field "' + key + '" must be numeric.');
        }
    }

    private static Datetime parseScoredAt(String value) {
        Matcher matcher = Pattern.compile(
            '^(\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2})(?:\\.\\d+)?(Z|[+-]\\d{2}:?\\d{2})$'
        ).matcher(value);
        if (!matcher.matches()) {
            throw new ScoringException('Lambda scored_at must be an ISO-8601 timestamp with a timezone.');
        }

        Datetime parsed;
        try {
            parsed = Datetime.valueOfGmt(matcher.group(1).replace('T', ' '));
        } catch (TypeException error) {
            throw new ScoringException('Lambda returned an invalid scored_at timestamp.');
        }

        String timezone = matcher.group(2);
        if (timezone != 'Z') {
            String offset = timezone.replace(':', '');
            Integer offsetMinutes =
                Integer.valueOf(offset.substring(1, 3)) * 60 +
                Integer.valueOf(offset.substring(3, 5));
            parsed = timezone.startsWith('+')
                ? parsed.addMinutes(-offsetMinutes)
                : parsed.addMinutes(offsetMinutes);
        }
        return parsed;
    }
}
