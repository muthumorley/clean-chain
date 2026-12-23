trigger ShipmentRiskCaseTrigger on Shipment__c (after insert, after update) {
    Map<Id, Shipment__c> highShipments = new Map<Id, Shipment__c>();

    for (Shipment__c shipment : Trigger.new) {
        Boolean newlyHigh = shipment.Risk_Band__c == 'High';
        if (Trigger.isUpdate) {
            newlyHigh = newlyHigh &&
                Trigger.oldMap.get(shipment.Id).Risk_Band__c != 'High';
        }
        if (!newlyHigh || shipment.Risk_Score__c == null ||
            String.isBlank(shipment.Evidence_Hash__c)) {
            continue;
        }

        highShipments.put(shipment.Id, shipment);
    }

    if (!highShipments.isEmpty()) {
        ShipmentSlackAlertHandler.enqueueHighBandAlerts(highShipments.keySet());
    }

    if (highShipments.isEmpty()) {
        return;
    }

    Set<Id> shipmentsWithOpenCases = new Set<Id>();
    for (Case existingCase : [
        SELECT Shipment__c
        FROM Case
        WHERE Shipment__c IN :highShipments.keySet()
            AND IsClosed = false
    ]) {
        shipmentsWithOpenCases.add(existingCase.Shipment__c);
    }

    List<Case> casesToInsert = new List<Case>();
    for (Shipment__c shipment : highShipments.values()) {
        if (shipmentsWithOpenCases.contains(shipment.Id)) {
            continue;
        }

        String shipmentRef = String.isBlank(shipment.Shipment_Ref__c)
            ? String.valueOf(shipment.Id)
            : shipment.Shipment_Ref__c;
        casesToInsert.add(new Case(
            Subject = 'High shipment risk: ' + shipmentRef,
            Status = 'New',
            Origin = 'Web',
            Shipment__c = shipment.Id,
            Risk_Score__c = shipment.Risk_Score__c,
            Evidence_Hash__c = shipment.Evidence_Hash__c
        ));
    }

    if (!casesToInsert.isEmpty()) {
        insert casesToInsert;
    }
}
