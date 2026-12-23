public without sharing class ShipmentScoringCalloutQueueable
    implements Queueable, Database.AllowsCallouts {
    private Id shipmentId;
    private Boolean retry;

    public ShipmentScoringCalloutQueueable(Id shipmentId, Boolean retry) {
        this.shipmentId = shipmentId;
        this.retry = retry;
    }

    public void execute(QueueableContext context) {
        System.attachFinalizer(new ShipmentScoringFinalizer(shipmentId));

        List<Shipment__c> shipments = [
            SELECT Id, Scoring_Input_Json__c, Scoring_Status__c
            FROM Shipment__c
            WHERE Id = :shipmentId
            LIMIT 1
        ];
        if (shipments.isEmpty()) {
            return;
        }

        Shipment__c shipment = shipments[0];
        Boolean eligible = retry
            ? shipment.Scoring_Status__c == 'Failed'
            : shipment.Scoring_Status__c == 'Scoring';
        if (!eligible) {
            return;
        }
        if (String.isBlank(shipment.Scoring_Input_Json__c)) {
            ShipmentScoringFinalizer.recordPermanentFailure(
                shipment.Id,
                'Scoring_Input_Json__c is required before scoring can start.'
            );
            return;
        }

        try {
            CleanChainScoringService.scoreShipment(
                shipmentId,
                shipment.Scoring_Input_Json__c
            );
            ShipmentScoringTriggerHandler.updateInternally(new Shipment__c(
                Id = shipmentId,
                Scoring_Status__c = 'Scored',
                Scoring_Error__c = null
            ));
        } catch (CleanChainScoringService.ScoringException error) {
            ShipmentScoringFinalizer.recordFailure(shipmentId, error.getMessage());
        } catch (System.CalloutException error) {
            ShipmentScoringFinalizer.recordFailure(shipmentId, error.getMessage());
        }
    }
}
