public without sharing class ShipmentSlackAlertHandler {
    @TestVisible
    private static Boolean suppressEnqueue = false;

    public static void enqueueHighBandAlerts(Set<Id> shipmentIds) {
        if (suppressEnqueue || shipmentIds == null || shipmentIds.isEmpty()) {
            return;
        }

        System.enqueueJob(
            new ShipmentSlackAlertQueueable(new List<Id>(shipmentIds), 1)
        );
    }
}
