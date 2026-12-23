import { parseCoordinate, downsamplePoints, parseRoute } from 'c/cleanChainRouteMap';

describe('Clean Chain route map logic', () => {
    it('parses valid coordinates and rejects invalid values', () => {
        expect(parseCoordinate({ lat: 50.26, lon: 19.02 })).toEqual([50.26, 19.02]);
        expect(parseCoordinate({ lat: 91, lon: 19 })).toBeNull();
        expect(parseCoordinate({ lat: 'bad', lon: 19 })).toBeNull();
    });

    it('downsamples tracks to at most 500 points', () => {
        const track = Array.from({ length: 1000 }, (_, index) => [index, index]);
        expect(downsamplePoints(track).length).toBe(500);
        expect(downsamplePoints(track, 10).length).toBe(10);
    });

    it('parses route, track and site changes', () => {
        const route = parseRoute({
            origin: { lat: 50.26, lon: 19.02 },
            destination: { lat: 51.34, lon: 12.37 },
            declared_route: [{ lat: 50.26, lon: 19.02 }, { lat: 51.34, lon: 12.37 }],
            track: [],
            site_changes: [{ lat: 50.5, lon: 18 }]
        });
        expect(route.origin).toEqual([50.26, 19.02]);
        expect(route.destination).toEqual([51.34, 12.37]);
        expect(route.declaredRoute.length).toBe(2);
        expect(route.siteChanges[0].index).toBe(1);
    });
});
