public without sharing class ShipmentScoringTriggerHandler {
    @TestVisible
    private static Boolean suppressAutomation = false;

    private static Set<Id> enqueuedShipmentIds = new Set<Id>();
    private static Set<Id> pendingTransitionIds = new Set<Id>();

    public static void beforeInsert(List<Shipment__c> shipments) {
        for (Shipment__c shipment : shipments) {
            shipment.Scoring_Status__c = 'Scoring';
            shipment.Scoring_Attempts__c = 0;
            shipment.Scoring_Error__c = null;
        }
    }

    public static void beforeUpdate(
        List<Shipment__c> shipments,
        Map<Id, SObject> oldMap
    ) {
        if (suppressAutomation) {
            return;
        }

        for (Shipment__c shipment : shipments) {
            Shipment__c oldShipment = (Shipment__c) oldMap.get(shipment.Id);
            if (shipment.Scoring_Status__c == 'Pending' &&
                oldShipment.Scoring_Status__c != 'Pending') {
                pendingTransitionIds.add(shipment.Id);
                shipment.Scoring_Status__c = 'Scoring';
                shipment.Scoring_Attempts__c = 0;
                shipment.Scoring_Error__c = null;
            }
        }
    }

    public static void afterInsert(List<Shipment__c> shipments) {
        if (suppressAutomation) {
            return;
        }

        for (Shipment__c shipment : shipments) {
            enqueueOnce(shipment.Id);
        }
    }

    public static void afterUpdate(
        List<Shipment__c> shipments,
        Map<Id, SObject> oldMap
    ) {
        if (suppressAutomation) {
            return;
        }

        for (Shipment__c shipment : shipments) {
            if (pendingTransitionIds.contains(shipment.Id)) {
                enqueueOnce(shipment.Id);
            }
        }
    }

    public static void updateInternally(Shipment__c shipment) {
        Boolean wasSuppressed = suppressAutomation;
        suppressAutomation = true;
        try {
            update shipment;
        } finally {
            suppressAutomation = wasSuppressed;
        }
    }

    private static void enqueueOnce(Id shipmentId) {
        if (shipmentId == null || enqueuedShipmentIds.contains(shipmentId)) {
            return;
        }
        enqueuedShipmentIds.add(shipmentId);
        System.enqueueJob(new ShipmentScoringCalloutQueueable(shipmentId, false));
    }
}
