"use client";

import { useEffect, useRef, useState } from "react";
import L from "leaflet";
import "leaflet/dist/leaflet.css";
import type { EstablishmentWithDetails } from "@/lib/db/business";
import {
  boundsForPositions, cartoTileUrl, DEFAULT_MAP_VIEW, MAP_ATTRIBUTION,
  MAP_MAX_NATIVE_ZOOM, type MapPosition, type MapViewport,
} from "@/lib/map/establishment-viewport";

interface RasterMapProps {
  pins: Array<{ data: EstablishmentWithDetails & MapPosition; color: string; ring: string }>;
  dark: boolean;
  initialView?: MapViewport;
  onViewChange?: (view: MapViewport) => void;
  onPinClick?: (establishment: EstablishmentWithDetails) => void;
  onBackToList?: () => void;
}

export function EstablishmentRasterMap({ pins, dark, initialView, onViewChange, onPinClick, onBackToList }: RasterMapProps) {
  const container = useRef<HTMLDivElement>(null);
  const mapRef = useRef<L.Map | null>(null);
  const tilesRef = useRef<L.TileLayer | null>(null);
  const markerLayer = useRef<L.LayerGroup | null>(null);
  const initialCamera = useRef(initialView);
  const firstPins = useRef(pins);
  const firstDark = useRef(dark);
  const didFit = useRef(false);
  const callbacks = useRef({ onViewChange, onPinClick });
  const [tilesState, setTilesState] = useState<"loading" | "ready" | "error">("loading");
  useEffect(() => {
    callbacks.current = { onViewChange, onPinClick };
  }, [onViewChange, onPinClick]);

  useEffect(() => {
    if (!container.current) return;
    const map = L.map(container.current, { preferCanvas: true, zoomControl: false, maxZoom: 22 });
    mapRef.current = map;
    const camera = initialCamera.current ?? DEFAULT_MAP_VIEW;
    const bounds = initialCamera.current ? null : boundsForPositions(firstPins.current.map((pin) => pin.data));
    if (bounds) {
      map.fitBounds([[bounds[0][1], bounds[0][0]], [bounds[1][1], bounds[1][0]]], { animate: false, padding: [24, 64], maxZoom: 18 });
      didFit.current = true;
    } else {
      map.setView(camera.center, camera.zoom);
      didFit.current = !!initialCamera.current;
    }
    const tiles = L.tileLayer(cartoTileUrl(firstDark.current), { maxNativeZoom: MAP_MAX_NATIVE_ZOOM, maxZoom: 22, attribution: MAP_ATTRIBUTION });
    tilesRef.current = tiles;
    const onTileLoad = () => setTilesState("ready");
    const onTileError = () => setTilesState((previous) => previous === "ready" ? previous : "error");
    tiles.on("tileload", onTileLoad).on("tileerror", onTileError).addTo(map);
    L.control.zoom({ position: "bottomright" }).addTo(map);
    markerLayer.current = L.layerGroup().addTo(map);
    map.on("dragstart zoomstart", () => { didFit.current = true; });
    map.on("moveend", () => {
      const center = map.getCenter();
      callbacks.current.onViewChange?.({ center: [center.lat, center.lng], zoom: map.getZoom() });
    });
    const resize = new ResizeObserver(() => map.invalidateSize({ pan: false }));
    resize.observe(container.current);
    return () => {
      resize.disconnect();
      map.remove();
      markerLayer.current = null;
      tilesRef.current = null;
      mapRef.current = null;
    };
  }, []);

  useEffect(() => {
    const tiles = tilesRef.current;
    if (tiles && dark !== firstDark.current) {
      firstDark.current = dark;
      tiles.setUrl(cartoTileUrl(dark));
    }
  }, [dark]);

  useEffect(() => {
    const markers = markerLayer.current;
    const map = mapRef.current;
    if (!markers || !map) return;
    const bounds = didFit.current ? null : boundsForPositions(pins.map((pin) => pin.data));
    if (bounds) {
      didFit.current = true;
      map.fitBounds([[bounds[0][1], bounds[0][0]], [bounds[1][1], bounds[1][0]]], { animate: false, padding: [24, 64], maxZoom: 18 });
    }
    markers.clearLayers();
    for (const { data, color, ring } of pins) {
      const label = document.createElement("span");
      label.textContent = data.name || "Establishment";
      L.circleMarker([data.lat, data.lng], { radius: 7, fillColor: color, color: ring, weight: 2, fillOpacity: 0.85 })
        .bindTooltip(label)
        .on("click", () => callbacks.current.onPinClick?.(data))
        .addTo(markers);
    }
  }, [pins]);

  return (
    <div className="relative h-full w-full">
      <div ref={container} aria-label="Establishment map (basic mode)" className="h-full w-full" />
      <div className="pointer-events-none absolute inset-x-3 top-[calc(max(env(safe-area-inset-top),var(--device-safe-top,0px))+5rem)] z-[500] flex justify-center">
        <div className="pointer-events-auto rounded-lg border bg-background/95 px-3 py-2 text-sm shadow-sm">
          <span role="status">{tilesState === "error" ? "Map streets unavailable. Pins are still usable." : tilesState === "loading" ? "Loading basic map…" : "Basic map"}</span>
          {tilesState === "error" ? <button type="button" className="ml-3 underline" onClick={() => { setTilesState("loading"); tilesRef.current?.redraw(); }}>Retry</button> : null}
          {onBackToList ? <button type="button" className="ml-3 underline" onClick={onBackToList}>List view</button> : null}
        </div>
      </div>
    </div>
  );
}
