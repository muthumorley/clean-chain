// Clean Chain demo data. SIMULATED. Generated from the Step 1 scoring engine; safe to re-run.
// Run:  sf apex run --file scripts/apex/seed.apex --target-org <alias>
delete [SELECT Id FROM Case WHERE Shipment__r.Shipment_Ref__c IN ('TRUCK-4471','TRUCK-2208')];
delete [SELECT Id FROM Shipment__c WHERE Shipment_Ref__c IN ('TRUCK-4471','TRUCK-2208')];

// ---- TRUCK-4471: 87.7 (High) ----
Site__c plant_pl_01 = new Site__c(Site_Ref__c='PLANT-PL-01', Name='Licensed recycling plant, Poland', Site_Type__c='Licensed Plant', Permit_Number__c='PL-PERMIT-0001', Latest_Change_Index__c=0.02, Change_Source__c='Simulated', Location__Latitude__s=52.406400, Location__Longitude__s=16.925200);
Site__c rural_01 = new Site__c(Site_Ref__c='RURAL-01', Name='Unlisted rural site RURAL-01', Site_Type__c='Unlisted Site', Latest_Change_Index__c=0.78, Change_Source__c='Simulated', Location__Latitude__s=52.495429, Location__Longitude__s=16.335544);
List<Site__c> sites_plant_pl_01 = new List<Site__c>{plant_pl_01, rural_01};
upsert sites_plant_pl_01 Site__c.Site_Ref__c;
Shipment__c truck_4471 = new Shipment__c(Shipment_Ref__c='TRUCK-4471', Waste_Type__c='plastic', Tonnes__c=20.0, Origin__Latitude__s=53.349800, Origin__Longitude__s=-6.260300, Destination__c=plant_pl_01.Id, Paperwork_Valid__c=true, Status__c='Flagged', Risk_Score__c=87.7, Risk_Band__c='High', Last_Scored__c=System.now());
insert truck_4471;
insert new List<Finding__c>{
    new Finding__c(Shipment__c=truck_4471.Id, Check__c='Unplanned Stop', Value__c=1.00, Weight__c=0.25, Points__c=25.0, Reason__c='Unplanned stop of 3.5 h, 7.8 km from the declared route'),
    new Finding__c(Shipment__c=truck_4471.Id, Check__c='Route Deviation', Value__c=0.31, Weight__c=0.15, Points__c=4.7, Reason__c='Max distance from declared route: 7.8 km'),
    new Finding__c(Shipment__c=truck_4471.Id, Check__c='Destination No Change', Value__c=0.93, Weight__c=0.30, Points__c=28.0, Reason__c='Declared destination change index 0.02 (expected >= 0.30 after a delivery)'),
    new Finding__c(Shipment__c=truck_4471.Id, Check__c='Unlisted Site Change', Value__c=1.00, Weight__c=0.30, Points__c=30.0, Reason__c='Unlisted site RURAL-01 next to the stop has change index 0.78 (new pile / track)', Site__c=rural_01.Id)
};
insert new Case(Subject='Inspect first: TRUCK-4471 (risk 88)', Description='Created from seeded demo data. See findings on the shipment.', Priority='High', Status='New', Shipment__c=truck_4471.Id, Risk_Score__c=87.7);

// ---- TRUCK-2208: 0.0 (Low) ----
Site__c plant_pl_02 = new Site__c(Site_Ref__c='PLANT-PL-02', Name='Licensed recycling plant B, Poland', Site_Type__c='Licensed Plant', Permit_Number__c='PL-PERMIT-0002', Latest_Change_Index__c=0.55, Change_Source__c='Simulated', Location__Latitude__s=52.406400, Location__Longitude__s=16.925200);
List<Site__c> sites_plant_pl_02 = new List<Site__c>{plant_pl_02};
upsert sites_plant_pl_02 Site__c.Site_Ref__c;
Shipment__c truck_2208 = new Shipment__c(Shipment_Ref__c='TRUCK-2208', Waste_Type__c='plastic', Tonnes__c=18.0, Origin__Latitude__s=53.349800, Origin__Longitude__s=-6.260300, Destination__c=plant_pl_02.Id, Paperwork_Valid__c=true, Status__c='Delivered', Risk_Score__c=0.0, Risk_Band__c='Low', Last_Scored__c=System.now());
insert truck_2208;
insert new List<Finding__c>{
    new Finding__c(Shipment__c=truck_2208.Id, Check__c='Unplanned Stop', Value__c=0.00, Weight__c=0.25, Points__c=0.0, Reason__c='No unplanned stops'),
    new Finding__c(Shipment__c=truck_2208.Id, Check__c='Route Deviation', Value__c=0.00, Weight__c=0.15, Points__c=0.0, Reason__c='Max distance from declared route: 0.0 km'),
    new Finding__c(Shipment__c=truck_2208.Id, Check__c='Destination No Change', Value__c=0.00, Weight__c=0.30, Points__c=0.0, Reason__c='Declared destination change index 0.55 (expected >= 0.30 after a delivery)'),
    new Finding__c(Shipment__c=truck_2208.Id, Check__c='Unlisted Site Change', Value__c=0.00, Weight__c=0.30, Points__c=0.0, Reason__c='No unlisted site linked to a stop')
};

System.debug('Seeded ' + [SELECT COUNT() FROM Shipment__c] + ' shipments, ' + [SELECT COUNT() FROM Finding__c] + ' findings.');
