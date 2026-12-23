import { LightningElement, api, wire } from 'lwc';
import { getRecord, getFieldValue } from 'lightning/uiRecordApi';
import { loadScript, loadStyle } from 'lightning/platformResourceLoader';
import LEAFLET_RESOURCE from '@salesforce/resourceUrl/leaflet';
import SCORING_JSON from '@salesforce/schema/Shipment__c.Scoring_Input_Json__c';

const MAX_TRACK_POINTS = 500;

export function downsamplePoints(points, maximum = MAX_TRACK_POINTS) {
    if (!Array.isArray(points) || points.length <= maximum) {
        return Array.isArray(points) ? points : [];
    }
    if (maximum <= 1) {
        return [points[0]];
    }
    const result = [];
    const step = (points.length - 1) / (maximum - 1);
    for (let index = 0; index < maximum; index++) {
        result.push(points[Math.round(index * step)]);
    }
    return result;
}

export function parseCoordinate(value) {
    const lat = Number(value && value.lat);
    const lon = Number(value && value.lon);
    if (!Number.isFinite(lat) || !Number.isFinite(lon) ||
        lat < -90 || lat > 90 || lon < -180 || lon > 180) {
        return null;
    }
    return [lat, lon];
}

export function parseRoute(payload) {
    if (!payload || typeof payload !== 'object') {
        return { origin: null, destination: null, declaredRoute: [], track: [], siteChanges: [] };
    }
    const origin = parseCoordinate(payload.origin);
    const destination = parseCoordinate(payload.destination);
    const toCoordinates = (items) => Array.isArray(items)
        ? downsamplePoints(items.map(parseCoordinate).filter((item) => item !== null))
        : [];
    const declaredRoute = toCoordinates(payload.declared_route);
    const track = toCoordinates(payload.track);
    const siteChanges = Array.isArray(payload.site_changes)
        ? payload.site_changes.map((change, index) => ({
            coordinate: parseCoordinate(change),
            index: index + 1
        })).filter((change) => change.coordinate !== null)
        : [];
    return { origin, destination, declaredRoute, track, siteChanges };
}

export default class CleanChainRouteMap extends LightningElement {
    @api recordId;
    leafletLoaded = false;
    isEmpty = true;
    hasError = false;
    emptyMessage = 'No route data is available for this shipment.';
    map;

    @wire(getRecord, {
        recordId: '$recordId',
        fields: [SCORING_JSON]
    })
    shipment;

    renderedCallback() {
        const json = getFieldValue(this.shipment.data, SCORING_JSON);
        if (!this.leafletLoaded && json !== undefined) {
            this.leafletLoaded = true;
            this.initialize(json);
        }
    }

    async initialize(json) {
        try {
            await loadScript(this, LEAFLET_RESOURCE + '/dist/leaflet.js');
            await loadStyle(this, LEAFLET_RESOURCE + '/dist/leaflet.css');
        } catch (error) {
            this.hasError = true;
            this.emptyMessage = 'The route map could not be loaded.';
            return;
        }

        if (!json) {
            this.isEmpty = true;
            return;
        }

        let payload;
        try {
            payload = JSON.parse(json);
        } catch (error) {
            this.hasError = true;
            this.emptyMessage = 'The stored route data is not valid JSON.';
            return;
        }

        const route = parseRoute(payload);
        if (!route.origin && !route.destination &&
            route.declaredRoute.length === 0 && route.track.length === 0 &&
            route.siteChanges.length === 0) {
            this.isEmpty = true;
            return;
        }

        this.isEmpty = false;
        this.renderMap(route);
    }

    renderMap(route) {
        const container = this.template.querySelector('.map-container');
        if (!container || !window.L) {
            return;
        }
        if (this.map) {
            this.map.remove();
        }

        this.map = window.L.map(container).setView(
            route.origin || route.destination || route.declaredRoute[0] || route.track[0] || route.siteChanges[0].coordinate,
            6
        );
        window.L.tileLayer('https://tile.openstreetmap.org/{z}/{x}/{y}.png', {
            maxZoom: 19,
            attribution: '&copy; OpenStreetMap contributors'
        }).addTo(this.map);

        if (route.origin) {
            window.L.marker(route.origin).bindPopup('Origin').addTo(this.map);
        }
        if (route.destination) {
            window.L.marker(route.destination).bindPopup('Destination').addTo(this.map);
        }
        if (route.declaredRoute.length > 1) {
            window.L.polyline(route.declaredRoute, { color: 'blue', weight: 4 }).addTo(this.map);
        }
        if (route.track.length > 1) {
            window.L.polyline(route.track, { color: 'red', weight: 3 }).addTo(this.map);
        }
        route.siteChanges.forEach((change) => {
            window.L.circleMarker(change.coordinate, {
                radius: 8,
                color: '#b42318',
                fillOpacity: 0.8
            }).bindPopup('Change ' + change.index).addTo(this.map);
        });

        const bounds = [];
        if (route.origin) bounds.push(route.origin);
        if (route.destination) bounds.push(route.destination);
        route.declaredRoute.forEach((point) => bounds.push(point));
        route.track.forEach((point) => bounds.push(point));
        route.siteChanges.forEach((change) => bounds.push(change.coordinate));
        if (bounds.length > 1) {
            this.map.fitBounds(window.L.latLngBounds(bounds), { padding: [20, 20] });
        }
    }
}
