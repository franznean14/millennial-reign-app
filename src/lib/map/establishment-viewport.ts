export type MapPosition = { lat: number; lng: number };
export type MapViewport = { center: [number, number]; zoom: number };
export type MapBounds = [[number, number], [number, number]];

const MAX_MAP_LATITUDE = 85.051129;

export function hasMapPosition<T extends { lat?: number | null; lng?: number | null }>(
  point: T,
): point is T & MapPosition {
  const { lat, lng } = point;
  return typeof lat === "number" && Number.isFinite(lat) && Math.abs(lat) <= MAX_MAP_LATITUDE
    && typeof lng === "number" && Number.isFinite(lng) && Math.abs(lng) <= 180;
}

export function isMapViewport(view: MapViewport | undefined): view is MapViewport {
  return !!view && hasMapPosition({ lat: view.center[0], lng: view.center[1] })
    && Number.isFinite(view.zoom) && view.zoom >= 0 && view.zoom <= 22;
}

export function boundsForPositions(points: readonly MapPosition[]): MapBounds | null {
  if (points.length === 0) return null;
  let south = MAX_MAP_LATITUDE, north = -MAX_MAP_LATITUDE, west = 180, east = -180;
  for (const { lat, lng } of points) {
    south = Math.min(south, lat); north = Math.max(north, lat);
    west = Math.min(west, lng); east = Math.max(east, lng);
  }
  const y = Math.max((north - south) * 0.15, 0.001);
  const x = Math.max((east - west) * 0.15, 0.001);
  return [
    [Math.max(-180, west - x), Math.max(-MAX_MAP_LATITUDE, south - y)],
    [Math.min(180, east + x), Math.min(MAX_MAP_LATITUDE, north + y)],
  ];
}

export const DEFAULT_MAP_VIEW: MapViewport = { center: [14.5995, 120.9842], zoom: 13 };
export const MAP_MAX_NATIVE_ZOOM = 19;
export const MAP_ATTRIBUTION = '&copy; <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a> contributors &copy; <a href="https://carto.com/attributions">CARTO</a>';

export function cartoTileUrl(dark: boolean) {
  return `https://basemaps.cartocdn.com/${dark ? "dark_all" : "light_all"}/{z}/{x}/{y}.png`;
}
