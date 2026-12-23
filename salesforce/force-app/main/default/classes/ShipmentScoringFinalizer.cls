public without sharing class ShipmentScoringFinalizer implements Finalizer {
    private static final Integer MAX_RETRIES = 3;
    private static final Integer RETRY_DELAY_MINUTES = 1;
    private static final Integer ERROR_FIELD_LENGTH = 255;

    private Id shipmentId;

    public ShipmentScoringFinalizer(Id shipmentId) {
        this.shipmentId = shipmentId;
    }

    public void execute(FinalizerContext context) {
        Exception failure = context.getException();
        if (failure != null) {
            recordFailure(shipmentId, failure.getTypeName() + ': ' + failure.getMessage());
        }
    }

    public static void recordPermanentFailure(Id shipmentId, String message) {
        List<Shipment__c> shipments = [
            SELECT Id, Scoring_Attempts__c
            FROM Shipment__c
            WHERE Id = :shipmentId
            LIMIT 1
        ];
        if (shipments.isEmpty()) {
            return;
        }

        Shipment__c shipment = shipments[0];
        Integer attempts = currentAttempts(shipment.Scoring_Attempts__c) + 1;
        ShipmentScoringTriggerHandler.updateInternally(new Shipment__c(
            Id = shipment.Id,
            Scoring_Status__c = 'Failed',
            Scoring_Error__c = truncate(message),
            Scoring_Attempts__c = attempts
        ));
    }

    public static void recordFailure(Id shipmentId, String message) {
        List<Shipment__c> shipments = [
            SELECT Id, Scoring_Attempts__c
            FROM Shipment__c
            WHERE Id = :shipmentId
            LIMIT 1
        ];
        if (shipments.isEmpty()) {
            return;
        }

        Shipment__c shipment = shipments[0];
        Integer attempts = currentAttempts(shipment.Scoring_Attempts__c) + 1;
        String errorMessage = truncate(message);
        ShipmentScoringTriggerHandler.updateInternally(new Shipment__c(
            Id = shipment.Id,
            Scoring_Status__c = 'Failed',
            Scoring_Error__c = errorMessage,
            Scoring_Attempts__c = attempts
        ));

        if (shouldRetry(attempts)) {
            try {
                System.enqueueJob(
                    new ShipmentScoringCalloutQueueable(shipment.Id, true),
                    RETRY_DELAY_MINUTES
                );
            } catch (System.AsyncException enqueueError) {
                ShipmentScoringTriggerHandler.updateInternally(new Shipment__c(
                    Id = shipment.Id,
                    Scoring_Error__c = truncate(
                        errorMessage + ' Retry scheduling failed: ' + enqueueError.getMessage()
                    )
                ));
            }
        }
    }

    @TestVisible
    private static Boolean shouldRetry(Integer failedAttempts) {
        return failedAttempts > 0 && failedAttempts <= MAX_RETRIES;
    }

    private static Integer currentAttempts(Decimal attempts) {
        return attempts == null ? 0 : attempts.intValue();
    }

    private static String truncate(String message) {
        String safeMessage = String.isBlank(message)
            ? 'Scoring failed without an error message.'
            : message;
        return safeMessage.length() > ERROR_FIELD_LENGTH
            ? safeMessage.substring(0, ERROR_FIELD_LENGTH)
            : safeMessage;
    }
}
