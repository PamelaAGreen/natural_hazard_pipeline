/* Everything the map shows, in one place. app.js reads this and has no layer,
   metric, band, color or label of its own: to add a metric, a band or an
   overlay layer, add an entry here.

   Column names come from configs/_web.yaml (the exported columns). */

// Colors. Okabe-Ito hues for the flood zones, the gauge-gap outline and the
// gauges (safe for the common kinds of color blindness); ColorBrewer Purples,
// 5 of 6 classes, for the sequential choropleth (light to dark, so it also
// reads in grayscale). Structures are warm (dark red, orange, grey) so they
// stand out from the blue flood zones; dark red and orange also differ in
// lightness, not only in hue.
const COLORS = {
  sfha: '#0072B2',        // flood zone: 100-year (SFHA)
  pct02: '#56B4E9',       // flood zone: additional risk in a 500-year flood
  structSfha: '#a50f15',  // structure in the 100-year (SFHA): dark red
  structPct02: '#f28e1c', // structure with additional risk in a 500-year flood: orange
  structOutside: '#8c8c8c', // structure outside both: grey
  // Building outlines use the same red and orange as the NSI points, so one
  // color means one flood band on both layers.
  buildingOutside: '#e6d6ad',   // matched building outside both: light tan
  buildingUnmatched: '#a3a3a3', // building with no NSI record: grey, whatever its band
  gap: '#D55E00',         // gauge-gap outline
  gaugeStream: '#222222',
  gaugeCoastal: '#009E73',
};

const CONFIG = {
  basemapStyle: 'https://tiles.openfreemap.org/styles/positron',

  // Shown in the map's attribution control, next to the basemap's own credit.
  attribution: 'Data: FEMA NFHL, USACE NSI, USGS; USA Structures (FEMA/ORNL)',

  map: {
    minZoom: 7,                 // the subbasin tiles start at zoom 7
    maxZoom: 18,
    fitToSource: 'structures',  // first view: this source's extent (from its PMTiles header)
    fitPadding: 24,
  },

  // PMTiles files under web/data/ and the layer name inside each.
  // Paths are relative to index.html.
  sources: {
    huc12:       { url: 'data/huc12.pmtiles',       layer: 'huc12' },
    flood_zones: { url: 'data/flood_zones.pmtiles', layer: 'flood_zones' },
    gauges:      { url: 'data/gauges.pmtiles',      layer: 'gauges' },
    structures:  { url: 'data/structures.pmtiles',  layer: 'structures' },
    buildings:   { url: 'data/buildings.pmtiles',   layer: 'buildings' },
  },

  // Flood bands. A subbasin value is the sum of the column "<part>_<metric suffix>"
  // over the band's parts: huc12 columns sfha_*, pct02_*, out_*.
  // scale: which color scale the band uses (see scales below).
  bands: [
    { id: 'sfha',   label: '100-year (SFHA)',                    parts: ['sfha'],          scale: 'flood' },
    { id: 'pct02',  label: 'Additional risk in a 500-year flood', parts: ['pct02'],         scale: 'flood' },
    { id: 'ext500', label: '500-year',                            parts: ['sfha', 'pct02'], scale: 'flood' },
    { id: 'out',    label: 'Outside both',                        parts: ['out'],           scale: 'outside' },
  ],
  defaultBand: 'sfha',
  bandHint: '100-year and 500-year include all structures within each flood zone. ' +
    'Additional risk: structures outside the 100-year flood zone that would flood in a 500-year flood. ' +
    'Many municipalities now plan for the 500-year flood as storms grow larger and more frequent.',

  // Color scales. The breaks of a scale are computed from the values of its
  // "basis" band for the chosen metric, so every band on the scale shares the
  // same colors and breaks: the same color means the same amount.
  scales: [
    { id: 'flood',   basis: 'ext500',
      legend: 'Shared color scale for the 100-year, additional risk and 500-year views; breaks from the 500-year values.' },
    { id: 'outside', basis: 'out',
      legend: 'Separate color scale for Outside both; breaks from its own values. Colors are not comparable with the flood views.' },
  ],

  // Metrics. suffix: the column suffix in huc12.pmtiles. format: usd | int.
  metrics: [
    { id: 'value', label: 'Structure value',  suffix: 'val_struct', format: 'usd',
      note: 'USACE modeled estimate of structure value, not assessed or market value.' },
    { id: 'count', label: 'Structures',       suffix: 'n_struct',   format: 'int' },
    { id: 'night', label: 'Night population', suffix: 'pop_night',  format: 'int',
      note: 'NSI estimate of people in the structures at 2 AM.' },
    { id: 'day',   label: 'Day population',   suffix: 'pop_day',    format: 'int',
      note: 'NSI estimate of people in the structures at 2 PM.' },
  ],
  defaultMetric: 'value',

  choropleth: {
    source: 'huc12',
    classes: 5,
    method: 'quantile',         // breaks from the data: quantiles of the non-zero values
    palette: ['#dadaeb', '#bcbddc', '#9e9ac8', '#756bb1', '#54278f'],
    noneColor: '#eceff1',       // subbasins with nothing in the band
    noneLabel: 'None in this band',
    fillOpacity: 0.8,
    outline: { color: '#6b6b8a', width: 0.6, opacity: 0.7 },
    statsZoom: 7,               // tiles read once at this zoom to get every subbasin's values
  },

  // Bold dashed outline: structures in the chosen band and no stream gauge.
  gaugeGap: {
    countColumn: 'n_struct',            // structures in the band (summed over its parts)
    gaugeColumn: 'n_gauges_stream',     // stream gauges in the subbasin
    color: COLORS.gap,
    width: 3.2,
    dash: [2, 1.4],
    label: 'No stream gauge',
    description: 'Structures in this band, but no stream gauge in the subbasin',
  },

  // Gauge icons, drawn in the browser (shape: circle | diamond).
  icons: [
    { name: 'gauge-stream',  shape: 'circle',  color: COLORS.gaugeStream },
    { name: 'gauge-coastal', shape: 'diamond', color: COLORS.gaugeCoastal },
  ],

  // Building popup text. The tiles leave out empty values, so every field is
  // read as "maybe missing" and a missing one is simply not shown.
  //   bands        flood_band value -> label, as the legend and toggles say it
  //   nsiBands     the same bands as a short phrase, for the "NSI point method" line
  //   rows(p, f)   the lines of the popup for the feature properties p; f has the
  //                formatters int and usd. Returns { title, lines: [[label, value]] }.
  buildingPopup: {
    bands: { 'SFHA': '100-year (SFHA)', '0.2 PCT': 'Additional risk in a 500-year flood', 'OUTSIDE': 'Outside both' },
    nsiBands: { 'SFHA': '100-year (SFHA)', '0.2 PCT': 'additional risk in a 500-year flood', 'OUTSIDE': 'outside' },
    rows(p, f) {
      const has = (v) => v !== undefined && v !== null && v !== '';
      const band = (v) => (has(v) ? (this.bands[v] || v) : null);
      const lines = [];
      const pair = (label, under, over) => {
        if (!has(under) && !has(over)) return;
        const part = (v, text) => (has(v) ? f.int(v) + ' ' + text : 'unknown ' + text);
        lines.push([label, part(under, 'under 65') + ', ' + part(over, 'aged 65 and over')]);
      };
      if (!(p.matched === true || p.matched === 'true')) {
        lines.push(['', 'No NSI record']);
        if (has(p.occ_cls)) lines.push(['Occupancy class (USA Structures)', p.occ_cls]);
        if (has(p.flood_band)) lines.push(['Flood band', band(p.flood_band)]);
        return { title: 'Building (USA Structures outline)', lines };
      }
      if (has(p.flood_band)) lines.push(['Flood band', band(p.flood_band)]);
      if (has(p.flood_band_nsi) && p.flood_band_nsi !== p.flood_band) {
        lines.push(['NSI point method', this.nsiBands[p.flood_band_nsi] || p.flood_band_nsi]);
      }
      if (has(p.use_type)) lines.push(['Use type', p.use_type]);
      if (has(p.occ_codes)) lines.push(['Occupancy codes', p.occ_codes]);
      if (has(p.n_nsi)) lines.push(['NSI structures', f.int(p.n_nsi)]);
      if (has(p.val_struct)) lines.push(['Structure value', f.usd(p.val_struct) + ' (USACE modeled estimate)']);
      pair('Night population (2 AM)', p.pop2amu65, p.pop2amo65);
      pair('Day population (2 PM)', p.pop2pmu65, p.pop2pmo65);
      return { title: 'Building (USA Structures outline)', lines };
    },
  },

  // Overlay layers, in drawing order. Each entry is a toggle in the panel.
  //   layers      MapLibre layer specs (the source is added for you)
  //   belowLabels draw under the basemap's place names
  //   aboveGap    draw above the gauge-gap outline
  //   legend      rows shown while the overlay is on (kind: swatch|circle|diamond)
  //   popup       optional: the name of a popup builder in this file (clicking a
  //               feature of the overlay's layers opens it)
  overlays: [
    {
      id: 'flood_zones',
      label: 'Flood zones',
      source: 'flood_zones',
      defaultOn: false,
      belowLabels: true,
      aboveGap: false,
      layers: [{
        id: 'flood-zones-fill',
        type: 'fill',
        'source-layer': 'flood_zones',
        paint: {
          'fill-color': ['case', ['==', ['get', 'SFHA_TF'], 'T'], COLORS.sfha, COLORS.pct02],
          'fill-opacity': 0.55,
        },
      }],
      legend: [
        { kind: 'swatch', color: COLORS.sfha,  label: '100-year (SFHA)' },
        { kind: 'swatch', color: COLORS.pct02, label: 'Additional risk in a 500-year flood' },
      ],
    },
    {
      id: 'buildings',
      label: 'Buildings (USA Structures outlines)',
      note: 'zoom 13 and closer',
      source: 'buildings',
      defaultOn: true,
      belowLabels: true,
      aboveGap: false,
      popup: 'buildingPopup',
      layers: [
        {
          id: 'buildings-fill',
          type: 'fill',
          'source-layer': 'buildings',
          minzoom: 13,
          paint: {
            // not matched (or no matched value) is grey whatever the band
            'fill-color': ['case',
              ['!=', ['get', 'matched'], true], COLORS.buildingUnmatched,
              ['match', ['get', 'flood_band'],
                'SFHA', COLORS.structSfha,
                '0.2 PCT', COLORS.structPct02,
                COLORS.buildingOutside]],
            'fill-opacity': 0.9,
          },
        },
        {
          id: 'buildings-outline',
          type: 'line',
          'source-layer': 'buildings',
          minzoom: 14,
          paint: {
            'line-color': '#000000',
            'line-opacity': 0.3,
            'line-width': ['interpolate', ['linear'], ['zoom'], 14, 0.3, 17, 0.8],
          },
        },
      ],
      legend: [
        { kind: 'swatch', color: COLORS.structSfha,       label: '100-year (SFHA)' },
        { kind: 'swatch', color: COLORS.structPct02,      label: 'Additional risk in a 500-year flood' },
        { kind: 'swatch', color: COLORS.buildingOutside,  label: 'Outside both' },
        { kind: 'swatch', color: COLORS.buildingUnmatched, label: 'No NSI record (any flood band)' },
      ],
    },
    {
      id: 'structures',
      label: 'NSI structures (points)',   // used by the toggle, the legend, and any popup text
      note: 'zoom 11 and closer',
      source: 'structures',
      defaultOn: false,
      belowLabels: false,
      aboveGap: true,
      layers: [{
        id: 'structures-circle',
        type: 'circle',
        'source-layer': 'structures',
        minzoom: 11,
        paint: {
          'circle-radius': ['interpolate', ['linear'], ['zoom'], 11, 1.6, 14, 3, 17, 6],
          'circle-color': ['match', ['get', 'flood_band'],
            'SFHA', COLORS.structSfha,
            '0.2 PCT', COLORS.structPct02,
            COLORS.structOutside],
          'circle-stroke-color': '#ffffff',
          'circle-stroke-width': ['interpolate', ['linear'], ['zoom'], 11, 0, 14, 0.6],
          'circle-opacity': 0.9,
        },
      }],
      legend: [
        { kind: 'circle', color: COLORS.structSfha,    label: '100-year (SFHA)' },
        { kind: 'circle', color: COLORS.structPct02,   label: 'Additional risk in a 500-year flood' },
        { kind: 'circle', color: COLORS.structOutside, label: 'Outside both' },
      ],
    },
    {
      id: 'gauges',
      label: 'Gauges',
      source: 'gauges',
      defaultOn: true,
      belowLabels: false,
      aboveGap: true,
      layers: [{
        id: 'gauges-symbol',
        type: 'symbol',
        'source-layer': 'gauges',
        layout: {
          // site_type_code: ST and ST-TS are stream gauges, OC-CO is coastal
          'icon-image': ['match', ['get', 'site_type_code'], 'OC-CO', 'gauge-coastal', 'gauge-stream'],
          'icon-size': ['interpolate', ['linear'], ['zoom'], 7, 0.5, 12, 0.75],
          'icon-allow-overlap': true,
          'icon-ignore-placement': true,
        },
      }],
      legend: [
        { kind: 'circle',  color: COLORS.gaugeStream,  label: 'Stream gauge' },
        { kind: 'diamond', color: COLORS.gaugeCoastal, label: 'Coastal gauge' },
      ],
    },
  ],
};
